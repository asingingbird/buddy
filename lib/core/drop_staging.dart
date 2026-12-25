import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'buddy_temp_dir.dart';
import 'log.dart';

/// A sandboxed Mac's drop staging: the vendored desktop_drop writes each
/// promised file (a photo dragged out of Photos, a Mail attachment) into
/// `Drops/<stamp>` in the app's own `tmp/`, and makes such a folder for every
/// drop. The sandbox keeps that `tmp/` beside `Library/` in the container
/// (`~/Library/Containers/<id>/Data/tmp`), and path_provider never names it.
/// Found from the private temporary directory [temp], the container's
/// `Library/Caches/<id>`; null for any other layout (an unsandboxed Mac's
/// temporary folder is the user's, shared by their apps). Linux and Windows
/// hand over the dropped files' own paths, and iOS and Android take no drops
/// (UNC-86).
Directory? sandboxDropStaging(Directory temp) {
  final parts = p.split(temp.path);
  for (var i = 0; i + 3 < parts.length; i++) {
    if (parts[i] == 'Library' &&
        parts[i + 1] == 'Containers' &&
        parts[i + 3] == 'Data') {
      return Directory(p.joinAll([...parts.take(i + 4), 'tmp', 'Drops']));
    }
  }
  return null;
}

/// How long a staged drop stays. Every drop is read while it is handled, and
/// what Buddy keeps of it is a copy in its own storage (an attachment, a
/// picture's bytes, an imported agent, skill or server), so a day-old one is
/// never still needed.
const stagedDropAge = Duration(days: 1);

/// Removes what [sandboxDropStaging] holds that is older than
/// [stagedDropAge], judged by each entry's own time (a drop's folder is
/// written when the drop arrives, while a promised file may keep its
/// original's older time). A link goes without being followed, and Drops
/// itself is never listed through a link. Returns how many entries could not
/// be read or removed.
Future<int> sweepStagedDrops({
  Future<Directory> Function()? tempDir,
  bool Function(Directory)? tempIsPrivate,
  DateTime? now,
}) async {
  final temp = await (tempDir ?? getTemporaryDirectory)();
  if (!(tempIsPrivate ?? buddyTempIsPrivate)(temp)) return 0;
  final drops = sandboxDropStaging(temp);
  if (drops == null) return 0;
  final type = await FileSystemEntity.type(drops.path, followLinks: false);
  if (type == FileSystemEntityType.link) return _remove(Link(drops.path));
  if (type != FileSystemEntityType.directory) return 0;
  final cutoff = (now ?? DateTime.now()).subtract(stagedDropAge);
  var failures = 0;
  try {
    await for (final entry in drops.list(followLinks: false)) {
      if (entry is Link) {
        failures += await _remove(entry);
        continue;
      }
      try {
        if ((await entry.stat()).modified.isBefore(cutoff)) {
          failures += await _remove(entry);
        }
      } on FileSystemException {
        failures++;
      }
    }
  } on FileSystemException {
    failures++;
  }
  return failures;
}

Future<int> _remove(FileSystemEntity entry) async {
  try {
    // A recursive delete removes the links inside without following them.
    await (entry is Link ? entry.delete() : entry.delete(recursive: true));
    return 0;
  } on FileSystemException {
    return 1;
  }
}

/// Runs [sweep] ([sweepStagedDrops] by default) once the first frame is
/// drawn, so the window never waits for it. Best effort: a failure is only
/// logged (UNC-86).
void sweepStagedDropsAfterFirstFrame({Future<int> Function()? sweep}) {
  SchedulerBinding.instance.addPostFrameCallback((_) {
    unawaited(_sweepLogged(sweep ?? sweepStagedDrops));
  });
}

Future<void> _sweepLogged(Future<int> Function() sweep) async {
  try {
    final failures = await sweep();
    if (failures > 0) {
      AppLog.warn('drops', 'could not remove $failures staged drops');
    }
  } on Object catch (error, stack) {
    AppLog.error('drops', 'staged drop sweep failed', error, stack);
  }
}
