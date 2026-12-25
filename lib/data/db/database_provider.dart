import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'database.dart' show AppDatabase;

final appDatabaseProvider = Provider<AppDatabase>((Ref ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});
