import 'native_secure_key_store_selector_io.dart' as impl;
import 'secure_key_store.dart';

/// Returns the Linux-only file-backed [SecureKeyStore] when running on Linux,
/// or null everywhere else so the caller falls back to [KeyringSecureKeyStore].
///
/// This indirection keeps `secure_key_store_provider.dart` — imported from the
/// app's root widget tree — from importing `dart:io` or
/// `file_secure_key_store.dart` itself: the selector is the ONLY place
/// `Platform.isLinux` and `FileSecureKeyStore` are referenced.
SecureKeyStore? maybeLinuxFileKeyStore({
  required Future<String> Function() resolvePath,
  required void Function() onKeyMissing,
  required void Function() onHardwareChanged,
}) => impl.maybeLinuxFileKeyStore(
  resolvePath: resolvePath,
  onKeyMissing: onKeyMissing,
  onHardwareChanged: onHardwareChanged,
);
