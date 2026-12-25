import 'dart:io';

import 'file_secure_key_store.dart';
import 'secure_key_store.dart';

/// Native selector: Linux gets the keyless, file-backed store (see
/// `secure_key_store_provider.dart` for why); every other native platform
/// returns null so the caller uses the OS keyring instead.
SecureKeyStore? maybeLinuxFileKeyStore({
  required Future<String> Function() resolvePath,
  required void Function() onKeyMissing,
  required void Function() onHardwareChanged,
}) {
  if (!Platform.isLinux) return null;
  return FileSecureKeyStore(
    resolvePath: resolvePath,
    onKeyMissing: onKeyMissing,
    onHardwareChanged: onHardwareChanged,
  );
}
