part of 'config_service.dart';

extension StreamedBackupWriter on ConfigService {
  Future<void> exportBackup(
    File file,
    BackupPlan plan,
    String passphrase, {
    int iterations = backupDefaultIterations,
    BackupCancellation? cancellation,
    void Function(BackupProgress)? onProgress,
  }) async {
    if (passphrase.length < kMinBackupPassphraseLength) {
      throw ArgumentError('Passphrase is too short');
    }
    await CommonPasswords.load();
    if (!isPassphraseStrongEnough(passphrase)) {
      throw ArgumentError('Passphrase is too weak');
    }
    // One lock with importBackup: a restore never runs while this reads.
    final release = await ConfigService._lockBackupWork(cancellation);
    try {
      await _writeBackup(
        file,
        plan,
        passphrase,
        iterations: iterations,
        cancellation: cancellation,
        onProgress: onProgress,
      );
    } finally {
      release();
    }
  }

  Future<void> _writeBackup(
    File file,
    BackupPlan plan,
    String passphrase, {
    required int iterations,
    BackupCancellation? cancellation,
    void Function(BackupProgress)? onProgress,
  }) async {
    final support = await getApplicationSupportDirectory();
    final directory = await support.createTemp('backup-export-');
    final partial = File('${directory.path}/backup');
    BackupProgress? lastScope;
    try {
      await BackupV3.write(
        partial,
        passphrase: passphrase,
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        secrets: plan.secrets,
        iterations: iterations,
        temporaryDirectory: directory,
        cancellation: cancellation,
        onProgress: (progress) {
          if (progress.phase == BackupPhase.exporting) lastScope = progress;
          // Assembling the private backup is still export work. Saving names
          // only the subsequent copy to the user's granted destination.
          final status =
              progress.phase == BackupPhase.saving && lastScope != null
              ? lastScope!
              : progress;
          onProgress?.call(
            BackupProgress(
              phase: status.phase,
              kind: status.kind,
              current: status.current,
              total: status.total,
              includesKeys: status.includesKeys,
              fraction: .9 * progress.fraction,
              completedBytes: progress.completedBytes,
              totalBytes: progress.totalBytes,
            ),
          );
        },
      );
      cancellation?.check();
      // A save grant can cover only this file, not its parent directory.
      final destination = await file.open(mode: FileMode.write);
      var saved = false;
      try {
        try {
          onProgress?.call(
            BackupProgress(
              phase: BackupPhase.saving,
              fraction: .9,
              completedBytes: lastScope?.completedBytes ?? 0,
              totalBytes: lastScope?.totalBytes ?? 0,
            ),
          );
          final total = await partial.length();
          var written = 0;
          await for (final bytes in partial.openRead()) {
            cancellation?.check();
            // Await the destination so slow save locations cannot queue the
            // rest of the backup in memory or count queued bytes as written.
            await destination.writeFrom(bytes);
            written += bytes.length;
            onProgress?.call(
              BackupProgress(
                phase: BackupPhase.saving,
                fraction: .9 + .09 * written / total,
                completedBytes: lastScope?.completedBytes ?? 0,
                totalBytes: lastScope?.totalBytes ?? 0,
              ),
            );
          }
          cancellation?.check();
          await destination.flush();
        } finally {
          await destination.close();
        }
        saved = true;
      } finally {
        // A cancelled or failed final copy must not leave a plausible-looking
        // backup at the chosen path. Close the handle before removing it.
        if (!saved && await file.exists()) await file.delete();
      }
      onProgress?.call(
        BackupProgress(
          phase: BackupPhase.saving,
          fraction: 1,
          completedBytes: lastScope?.completedBytes ?? 0,
          totalBytes: lastScope?.totalBytes ?? 0,
        ),
      );
    } finally {
      await directory.delete(recursive: true);
    }
  }
}
