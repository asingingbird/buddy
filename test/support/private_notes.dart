import 'dart:io';

/// The maintainer's private notes, the review tracker (`docs/review/`) and
/// the release privacy checklist (`docs/OWNER_PRIVACY_TODO.md`), sit beside a
/// checkout and aren't part of the public repository. A test that reads only
/// them is skipped where they are missing, as on CI; a test that also reads
/// public files leaves out just its private part.

/// Whether [path], a file or folder of the private notes, is here.
bool hasPrivateNote(String path) =>
    FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;

/// The `skip` of a test that reads only [path]: null where the note is here,
/// so the test runs, and otherwise why it is skipped.
String? skipWithoutPrivateNote(String path) => hasPrivateNote(path)
    ? null
    : "$path is in the maintainer's private notes, not in this checkout";
