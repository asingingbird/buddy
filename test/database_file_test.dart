import 'dart:io';

import 'package:buddy/data/db/database_file.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// The database is `buddy.ba` (owner, 2026-11-21).
void main() {
  test('the database is buddy.ba in its folder, and nothing is made yet', () {
    final dir = Directory.systemTemp.createTempSync('buddy-db-name-');
    addTearDown(() => dir.deleteSync(recursive: true));
    expect(databasePathIn(dir), p.join(dir.path, 'buddy.ba'));
    expect(dir.listSync(), isEmpty);
  });
}
