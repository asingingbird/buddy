import 'dart:io';

import 'package:archive/archive_io.dart';

import 'sources.dart';

/// Writes [archive]'s member from the archive file [from] to [dest].
///
/// Streams in both formats, so a large archive never lands in memory: a zip's
/// central directory finds the member and only it is inflated, and a tarball
/// is decoded entry by entry with only the member written out. Throws when the
/// archive holds no such file; a link or a directory of that name is not one.
Future<void> extractMember({
  required File from,
  required MirrorSourceArchive archive,
  required File dest,
}) async {
  await dest.parent.create(recursive: true);
  var found = false;
  void write(ArchiveFile entry) {
    if (found || !entry.isFile || entry.isSymbolicLink) return;
    if (_memberName(entry) != archive.member) return;
    final output = OutputFileStream(dest.path);
    try {
      entry.writeContent(output);
    } finally {
      output.closeSync();
    }
    found = true;
  }

  final input = InputFileStream(from.path);
  try {
    switch (archive.format) {
      case MirrorArchiveFormat.zip:
        ZipDecoder().decodeStream(input, verify: true).forEach(write);
      case MirrorArchiveFormat.tarGz:
        TarDecoder().decodeStream(
          GZipDecoder().decodeLazy(input, verify: true),
          verify: true,
          keepEntries: false,
          callback: write,
        );
    }
  } finally {
    await input.close();
  }
  if (!found) {
    throw StateError('${archive.member} is not in ${from.path}');
  }
}

/// A tarball may store its entries as `./name`; members are named without it.
String _memberName(ArchiveFile entry) =>
    entry.name.startsWith('./') ? entry.name.substring(2) : entry.name;
