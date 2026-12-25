import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/repos/settings_repo.dart';
import '../../data/secure/secure_key_store.dart';
import '../../data/secure/secure_key_store_provider.dart';

/// Where Weather's WAQI (aqicn.org) token is kept: the secure key store, as
/// every other credential is, so the privacy policy's word that credentials
/// use the Keychain, Keystore-backed storage or an encrypted file holds for
/// it too (owner, 2026-11-30, DOC-AB17 B).
///
/// Builds before then kept it in the settings table, under the same name;
/// [moveFromSettings] carries such a token over once, at launch. The
/// database's pre-upgrade copies keep the old value until they expire.
class WaqiTokenStore {
  WaqiTokenStore(this._settings, this._keys);

  final SettingsRepo _settings;
  final SecureKeyStore _keys;

  /// The key store slot: the name the settings table used, which a backup's
  /// keys section names the token by, so a backup's file is as before.
  static const keyRef = 'weather.waqiToken';

  Future<void>? _move;

  /// Moves a token an earlier build saved in the settings table into the key
  /// store, then removes it from the table: once a run, at launch ([load]
  /// waits for it). A token the key store already holds (one restored from a
  /// backup before the move could run) is kept, and the table's copy goes.
  /// A key store that can't take the token leaves it in the table, where
  /// [load] still finds it, for the next launch to move. Never throws.
  Future<void> moveFromSettings() => _move ??= _moveOnce();

  Future<void> _moveOnce() async {
    try {
      final saved = await _settings.getString(keyRef);
      if (saved == null) return;
      final token = saved.trim();
      if (token.isNotEmpty && !await _keys.has(keyRef)) {
        await _keys.write(keyRef, token);
      }
      // Its bytes too, not only the row (`removeSecret`).
      await _settings.removeSecret(keyRef);
    } on Object catch (e) {
      AppLog.warn('weather', 'WAQI token not moved to the key store: $e');
    }
  }

  /// The saved token, '' when there is none.
  ///
  /// Whether one is stored is asked first, so a token never saved raises no
  /// "couldn't be read" notice on Linux, as for the proxy's password
  /// (DATA-64.1 A). One the key store can't read loads as '', and air
  /// quality then comes from Open-Meteo's estimate until it is typed again.
  Future<String> load() async {
    await moveFromSettings();
    try {
      if (await _keys.has(keyRef)) {
        return (await _keys.read(keyRef))?.trim() ?? '';
      }
    } on Object catch (e) {
      AppLog.warn('weather', 'WAQI token unreadable: $e');
    }
    // A token the move couldn't carry over is still in the table.
    return (await _settings.getString(keyRef))?.trim() ?? '';
  }

  /// Saves [token] in the key store ('' removes it), and drops a copy the
  /// table may still hold, so the token typed is the one used. Throws when
  /// the key store can't take it.
  Future<void> save(String token) async {
    final value = token.trim();
    if (value.isEmpty) {
      await _keys.delete(keyRef);
    } else {
      await _keys.write(keyRef, value);
    }
    if (await _settings.getString(keyRef) != null) {
      await _settings.removeSecret(keyRef);
    }
  }
}

final waqiTokenStoreProvider = Provider<WaqiTokenStore>(
  (ref) => WaqiTokenStore(
    ref.watch(settingsRepoProvider),
    ref.watch(secureKeyStoreProvider),
  ),
);
