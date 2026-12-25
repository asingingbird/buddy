import 'dart:io';

import 'package:buddy/services/config/backup_staging.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('startup removes the backup folders an ended export left, and nothing '
      'else in the temporary directory', () async {
    final temp = await Directory.systemTemp.createTemp('buddy-cache-');
    addTearDown(() => temp.delete(recursive: true));
    // What a phone export writes: the backup in a folder of its own.
    final left = Directory('${temp.path}/${mobileBackupFolderPrefix}TPCDQB')
      ..createSync();
    File('${left.path}/buddy-2026-11-11.bbk').writeAsBytesSync([1, 2, 3]);
    final empty = Directory('${temp.path}/${mobileBackupFolderPrefix}X1Y2Z3')
      ..createSync();
    // Others' folders and a file that only shares the name stay.
    final kept = [
      Directory('${temp.path}/share_plus')..createSync(),
      Directory('${temp.path}/incoming')..createSync(),
      Directory('${temp.path}/buddy-temp-abc123')..createSync(),
    ];
    final file = File('${temp.path}/${mobileBackupFolderPrefix}note')
      ..writeAsStringSync('x');

    await clearMobileBackupCopies(temporaryDirectory: temp);

    expect(left.existsSync(), isFalse);
    expect(empty.existsSync(), isFalse);
    for (final dir in kept) {
      expect(dir.existsSync(), isTrue, reason: dir.path);
    }
    expect(file.existsSync(), isTrue);
  });

  test('a missing temporary directory is nothing to do', () async {
    final temp = await Directory.systemTemp.createTemp('buddy-cache-');
    await temp.delete();
    await clearMobileBackupCopies(temporaryDirectory: temp);
    expect(temp.existsSync(), isFalse);
  });
}
