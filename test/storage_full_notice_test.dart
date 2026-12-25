import 'dart:io';

import 'package:buddy/core/storage_full.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_turn.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:drift/drift.dart' show CouldNotRollBackException;
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';

SqliteException _sqlite(int code, String message) =>
    SqliteException(extendedResultCode: code, message: message);

/// CALL-58 B (owner, 2026-11-30): a save that fails because the storage is
/// full reads "Not enough storage space. Free some space and try again." /
/// “存储空间不足。请释放空间后重试。” wherever Buddy describes it (Call's
/// notice, Chat's, a stored reply's or check's red line), not "Something
/// went wrong."; any other failure reads as before.
void main() {
  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final lang = locale.languageCode;
    String notice(Object error) =>
        describeErrorNotice(l10n, error, context: ErrorContext.session).message;

    test('SQLite\'s "database or disk is full" reads storage full ($lang)', () {
      expect(
        notice(_sqlite(13, 'database or disk is full')),
        l10n.errorStorageFull,
      );
      expect(
        notice(
          CouldNotRollBackException(
            _sqlite(13, 'database or disk is full'),
            StackTrace.empty,
            _sqlite(1, 'cannot rollback'),
          ),
        ),
        l10n.errorStorageFull,
      );
      expect(notice(_sqlite(10, 'disk I/O error')), l10n.errorGeneral);
      expect(notice(_sqlite(19, 'constraint failed')), l10n.errorGeneral);
    });

    test('a write into Buddy\'s storage that found no room reads storage '
        'full; a bare file error keeps the general message ($lang)', () {
      FileSystemException fs(int code) => FileSystemException(
        'Cannot write file',
        'clip.wav',
        OSError('os error', code),
      );
      StorageWriteFailure write(int code) =>
          StorageWriteFailure(fs(code), operatingSystem: 'linux');
      expect(notice(write(28)), l10n.errorStorageFull);
      expect(notice(write(122)), l10n.errorStorageFull);
      expect(notice(write(13)), l10n.errorGeneral, reason: 'not writable');
      // A file of the user's that couldn't be read (REG-291 line 17).
      expect(notice(fs(28)), l10n.errorGeneral);
    });

    test('a stored full-disk failure reads storage full later, and an older '
        'build reads it as an unknown cause ($lang)', () {
      final stored = storeError(_sqlite(13, 'database or disk is full'));
      expect(stored, contains('"type":"unknown"'));
      expect(
        presentStoredError(l10n, stored, context: ErrorContext.chat),
        l10n.errorStorageFull,
      );
      expect(
        presentStoredError(
          l10n,
          storeError(_sqlite(10, 'disk I/O error')),
          context: ErrorContext.chat,
        ),
        l10n.errorGeneral,
      );
    });
  }

  test('the volume-full codes follow each system', () {
    FileSystemException fs(int code) =>
        FileSystemException('x', 'y', OSError('z', code));
    expect(isFileSystemFull(fs(28), operatingSystem: 'linux'), isTrue);
    expect(isFileSystemFull(fs(122), operatingSystem: 'android'), isTrue);
    expect(isFileSystemFull(fs(69), operatingSystem: 'ios'), isTrue);
    expect(isFileSystemFull(fs(69), operatingSystem: 'linux'), isFalse);
    expect(isFileSystemFull(fs(112), operatingSystem: 'windows'), isTrue);
    expect(isFileSystemFull(fs(39), operatingSystem: 'windows'), isTrue);
    expect(isFileSystemFull(fs(28), operatingSystem: 'windows'), isFalse);
  });

  // The app's database runs in its own isolate (drift_flutter), whose errors
  // arrive wrapped in DriftRemoteException: a call saved into a database
  // that has no room left is told as storage full.
  test('a call saved through the database isolate on a full database reads '
      'storage full', () async {
    final isolate = DriftIsolate.inCurrent(() => NativeDatabase.memory());
    // One client: closing it shuts the isolate's server down.
    final db = AppDatabase(await isolate.connect(singleClientMode: true));
    addTearDown(db.close);
    final pages = await db
        .customSelect('PRAGMA page_count')
        .map((row) => row.data.values.single as int)
        .getSingle();
    await db.customStatement('PRAGMA max_page_count = $pages');
    final repo = CallRepo(
      db,
      deleteAudio: (_) async {},
      sweepAudio: (_) async {},
    );
    Object? error;
    try {
      await repo.saveSession(
        sessionId: 's',
        language: 'en',
        turns: [CallTurn(id: 'u', role: Role.user, text: 'word ' * 20000)],
      );
    } catch (e) {
      error = e;
    }
    // SQLite ends the transaction itself on a full database, so drift's
    // ROLLBACK fails too: the error drift gives the save is that, its cause
    // the full database from the isolate.
    expect(error, isA<CouldNotRollBackException>());
    expect(
      (error! as CouldNotRollBackException).cause,
      isA<DriftRemoteException>(),
    );
    expect(isStorageFull(error), isTrue);
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(
      describeErrorNotice(l10n, error, context: ErrorContext.session).message,
      l10n.errorStorageFull,
    );
  });
}
