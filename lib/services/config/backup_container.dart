/// Shared metadata and errors for Buddy's BDY3 backup container.
class BackupContainer {
  static const String fileExtension = 'bbk';

  /// The name Back up offers before the save's date and time are added
  /// (`stampedFileName`): "buddy_20261125-153012.bbk" (owner, 2026-11-25,
  /// XC-70.6 A).
  static const String baseName = 'buddy.$fileExtension';
}

class BackupFormatException implements Exception {
  const BackupFormatException([this.message]);
  final String? message;

  @override
  String toString() => message ?? 'This backup format is not supported.';
}

class BackupCorruptException implements Exception {
  const BackupCorruptException();

  @override
  String toString() =>
      'This backup has been modified or damaged and cannot be restored.';
}

class BackupNewerVersionException implements Exception {
  const BackupNewerVersionException();

  @override
  String toString() => 'Backup requires a newer Buddy version';
}
