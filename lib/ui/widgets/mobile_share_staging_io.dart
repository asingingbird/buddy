import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../core/buddy_temp_dir.dart';

Future<String> stageForShare(String name, Uint8List data) async {
  final dir = await buddyTempDir();
  final staging = Directory(p.join(dir.path, 'buddy-share'));
  await staging.create(recursive: true);
  final cutoff = DateTime.now().subtract(const Duration(hours: 1));
  // Recent copies may still be read by the receiving app.
  await for (final entry in staging.list(followLinks: false)) {
    if (entry is Directory) {
      final files = await entry.list(followLinks: false).toList();
      final modified =
          (await (files.isEmpty ? entry : files.single).stat()).modified;
      if (modified.isBefore(cutoff)) {
        await entry.delete(recursive: true);
      }
    }
  }
  final delivery = await staging.createTemp('document-');
  final file = File(p.join(delivery.path, p.basename(name)));
  await file.writeAsBytes(data, flush: true);
  return file.path;
}
