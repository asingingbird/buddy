import 'dart:io';

import 'package:path/path.dart' as p;

/// The database's file name: `buddy.ba`, "Buddy archive", so the file isn't
/// taken for a SQLite database at a glance (owner, 2026-11-21). Only a name:
/// the file is still SQLite. What keeps it from other users is its folder,
/// the app's private data folder (mode 700 on Linux, the app's own
/// container elsewhere). Buddy was never released with drift's
/// `buddy.sqlite`, so it neither reads nor renames a file by that name.
const databaseFileName = 'buddy.ba';

/// The database's name before `buddy.ba`: a folder that still holds it is
/// renamed by hand (DATA-54). Until then the launch sweep deletes no
/// picture it set aside, as the old database's pictures look unused to the
/// new one (owner, 2026-11-24, DATA-55 line 2).
const legacyDatabaseFileName = 'buddy.sqlite';

/// The path of Buddy's database in [dir].
String databasePathIn(Directory dir) => p.join(dir.path, databaseFileName);
