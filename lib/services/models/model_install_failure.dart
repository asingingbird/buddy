import 'dart:io';

import '../../core/storage_full.dart';

/// A filesystem failure during an install into Buddy's model storage, not a
/// failure reading a file chosen by the user. OS codes have platform meanings.
class ModelInstallFailure implements Exception {
  ModelInstallFailure(this.cause, {String? operatingSystem})
    : operatingSystem = operatingSystem ?? Platform.operatingSystem;

  final FileSystemException cause;
  final String operatingSystem;

  ModelStorageFailureKind? get storageKind =>
      storageFailureKind(cause, operatingSystem: operatingSystem);

  @override
  String toString() => cause.toString();
}

/// What [cause] says of the storage written to: full, not writable, or
/// neither (null), read from its OS code as [operatingSystem] (this device's
/// by default) means it. A picture saved to a full disk is told by it too
/// (owner, 2026-11-30, DRAW-50.2 A).
ModelStorageFailureKind? storageFailureKind(
  FileSystemException cause, {
  String? operatingSystem,
}) {
  final os = operatingSystem ?? Platform.operatingSystem;
  // The full-disk codes are storage_full.dart's, shared with Call and Chat.
  if (isFileSystemFull(cause, operatingSystem: os)) {
    return ModelStorageFailureKind.full;
  }
  final code = cause.osError?.errorCode;
  if (os == 'windows') {
    if (code == 5 || code == 19) return ModelStorageFailureKind.notWritable;
  } else {
    if (code == 13 || code == 30 || code == 1) {
      return ModelStorageFailureKind.notWritable;
    }
  }
  return null;
}

enum ModelStorageFailureKind { full, notWritable }
