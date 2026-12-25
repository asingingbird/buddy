import 'package:buddy/app/privacy_notice.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/features/agents/workshop/workshop_intro.dart';
import 'package:drift/native.dart';

/// An in-memory database for a test that pumps the whole app shell.
///
/// The shell shows the first-run privacy notice on an empty database, and the
/// Workshop its introduction the first time it opens, either of which would
/// cover the screen the test is about. Marking them read makes the app behave
/// as it does for a returning user.
Future<AppDatabase> returningUserDatabase() async {
  final db = AppDatabase(NativeDatabase.memory());
  await markPrivacyNoticeSeen(db);
  await markWorkshopIntroSeen(db);
  return db;
}

/// Marks the first-run privacy notice acknowledged in [db].
Future<void> markPrivacyNoticeSeen(AppDatabase db) => db
    .into(db.appMeta)
    .insertOnConflictUpdate(
      AppMetaCompanion.insert(key: kPrivacyNoticeSeenKey, value: 'true'),
    );

/// Marks the Workshop's first-open introduction read in [db], for a test of
/// the Workshop that is not about the introduction.
Future<void> markWorkshopIntroSeen(AppDatabase db) => db
    .into(db.appMeta)
    .insertOnConflictUpdate(
      AppMetaCompanion.insert(key: kWorkshopIntroSeenKey, value: 'true'),
    );
