import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../services/notification/notification_service.dart';
import '../../services/settings/app_localizations_provider.dart';
import '../db/private_data_directory.dart';
import 'keyring_secure_key_store.dart';
import 'native_secure_key_store_selector.dart';
import 'secure_key_store.dart';

final secureKeyStoreProvider = Provider<SecureKeyStore>((ref) {
  // Linux: skip the OS keyring entirely. The shared libsecret / GNOME-Keyring
  // login keyring is a recurring source of lock/contention failures (a browser
  // touching the same collection can momentarily lock it), which used to block
  // saving or reading API keys. Instead, store secrets in a 0600 file encrypted
  // with a key derived from stable machine identity — no keyring call ever.
  //
  // The Linux check (`Platform.isLinux`) and the file-backed implementation
  // both live behind `maybeLinuxFileKeyStore`. See
  // `native_secure_key_store_selector.dart`.
  final linuxStore = maybeLinuxFileKeyStore(
    resolvePath: () async {
      final dir = await privateDataDirectory();
      return p.join(dir.path, 'secure_store.enc');
    },
    // If a requested key is absent locally, ask the user to re-enter it.
    // The message stays user-facing — no mention of
    // storage internals. The catalog is read inside the callback, not once at
    // construction: the store outlives a language change.
    onKeyMissing: () {
      final l10n = ref.read(appLocalizationsProvider);
      ref
          .read(notificationServiceProvider.notifier)
          .push(
            l10n.keyStoreReenterKey,
            level: NotificationLevel.warning,
            dedupeKey: 'secure.local.reentry',
          );
    },
    onHardwareChanged: () {
      final l10n = ref.read(appLocalizationsProvider);
      ref
          .read(notificationServiceProvider.notifier)
          .push(
            l10n.keyStoreHardwareChanged,
            level: NotificationLevel.warning,
            dedupeKey: 'secure.hardware.changed',
          );
    },
  );
  if (linuxStore != null) {
    return linuxStore;
  }

  // Everywhere else: the OS secure enclave (Keychain / EncryptedSharedPreferences
  // / DPAPI) via flutter_secure_storage.
  return KeyringSecureKeyStore(null, () {
    // The OS keyring is locked, so API keys can't be read/written. Tell the
    // user once (deduped) with an actionable message instead of only logging
    // the raw `libsecret_error: KeyringLocked` warning.
    final l10n = ref.read(appLocalizationsProvider);
    ref
        .read(notificationServiceProvider.notifier)
        .push(
          l10n.keyStoreKeyringLocked,
          level: NotificationLevel.error,
          dedupeKey: 'secure.keyring.locked',
        );
  });
});
