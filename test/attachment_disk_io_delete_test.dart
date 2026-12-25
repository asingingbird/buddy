import 'dart:io';

import 'package:buddy/data/attachments/attachment_disk_io.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

const _gone = PathNotFoundException(
  '/support/attachments/raced.png',
  OSError('No such file or directory', 2),
  'Cannot delete file',
);
const _denied = FileSystemException(
  'Cannot delete file',
  '/support/attachments/raced.png',
  OSError('Permission denied', 13),
);

/// A file that exists when checked and whose delete then fails with [error]
/// (or succeeds when it is null): for a [PathNotFoundException], another
/// removal (a reference release, Delete all data, a test's temp folder
/// going) took it between the check and the delete.
class _RacedFile implements File {
  _RacedFile(this.path, this.error, this.deletes);

  @override
  final String path;
  final FileSystemException? error;
  final List<String> deletes;

  @override
  Future<bool> exists() async => true;

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    deletes.add(path);
    if (error case final error?) throw error;
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The attachments directory as the orphan sweep lists it.
class _ListedDirectory implements Directory {
  _ListedDirectory(this.path, this.entries);

  @override
  final String path;
  final List<FileSystemEntity> entries;

  @override
  Future<bool> exists() async => true;

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => Stream.fromIterable(entries);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The folder the sweep sets files aside in, not there yet.
class _HoldingDirectory implements Directory {
  _HoldingDirectory(this.path);

  @override
  final String path;

  @override
  Future<bool> exists() async => false;

  @override
  Future<Directory> create({bool recursive = false}) async => this;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A listed file the sweep sets aside: its move fails with [error] (or
/// succeeds when it is null), and each move it was asked for is recorded.
class _HeldFile implements File {
  _HeldFile(this.path, this.error, this.moves);

  @override
  final String path;
  final FileSystemException? error;
  final List<String> moves;

  @override
  Future<bool> exists() async => true;

  @override
  Future<File> setLastModified(DateTime time) async => this;

  @override
  Future<File> rename(String newPath) async {
    moves.add(path);
    if (error case final error?) throw error;
    return this;
  }

  @override
  Future<File> copy(String newPath) async {
    if (error case final error?) throw error;
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A path no listed file has, as a place in the holding folder.
class _Absent implements File {
  _Absent(this.path);

  @override
  final String path;

  @override
  Future<bool> exists() async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  @override
  Future<String?> getApplicationSupportPath() async => '/support';
}

void main() {
  Future<List<String>> deleteRaced(FileSystemException error) async {
    final deletes = <String>[];
    await IOOverrides.runZoned(
      () => deleteAttachmentFile('/support/attachments/raced.png'),
      createFile: (path) => _RacedFile(path, error, deletes),
    );
    return deletes;
  }

  test('a file removed between the check and the delete counts as deleted '
      '(IMP-09, UNC-161)', () async {
    expect(await deleteRaced(_gone), ['/support/attachments/raced.png']);
  });

  test('a delete that fails for another reason still reports it', () async {
    await expectLater(
      deleteRaced(_denied),
      throwsA(
        isA<FileSystemException>().having(
          (e) => e is PathNotFoundException,
          'is PathNotFoundException',
          isFalse,
        ),
      ),
    );
  });

  test('deletes a file that is there and leaves a missing one alone', () async {
    final root = await Directory.systemTemp.createTemp('attachment-delete-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/kept.txt');
    await file.writeAsString('bytes');
    await deleteAttachmentFile(file.path);
    expect(await file.exists(), isFalse);
    await deleteAttachmentFile(file.path);
    expect(await file.exists(), isFalse);
  });

  group('orphan sweep', () {
    late PathProviderPlatform oldPaths;
    setUp(() {
      oldPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths();
    });
    tearDown(() => PathProviderPlatform.instance = oldPaths);

    /// Sweeps a listing of `raced.png` (untracked, whose move into the
    /// holding folder fails with [error]), `kept.png` (tracked) and
    /// `orphan.png` (untracked), and returns the moves it attempted.
    Future<List<String>> sweep(FileSystemException error) async {
      final moves = <String>[];
      const dir = '/support/attachments';
      final entries = [
        _HeldFile('$dir/raced.png', error, moves),
        _HeldFile('$dir/kept.png', null, moves),
        _HeldFile('$dir/orphan.png', null, moves),
      ];
      final db = AppDatabase(NativeDatabase.memory());
      try {
        await db
            .into(db.attachments)
            .insert(
              AttachmentsCompanion.insert(
                id: 'kept',
                path: 'kept.png',
                mime: 'image/png',
                bytes: 1,
                createdAt: 0,
                refCount: const Value(1),
              ),
            );
        await db
            .into(db.appMeta)
            .insert(
              AppMetaCompanion.insert(
                key: 'translate.imageHistory',
                value: '[{"id":"image","att":"kept"}]',
              ),
            );
        await IOOverrides.runZoned(
          () => AttachmentStore(db).recountReferences(),
          createDirectory: (path) => path == dir
              ? _ListedDirectory(path, entries)
              : _HoldingDirectory(path),
          createFile: (path) =>
              entries.where((file) => file.path == path).firstOrNull ??
              _Absent(path),
        );
      } finally {
        await db.close();
      }
      return moves;
    }

    test('a listed file a release removed before it is set aside counts as '
        'gone, and the sweep goes on', () async {
      expect(await sweep(_gone), [
        '/support/attachments/raced.png',
        '/support/attachments/orphan.png',
      ]);
    });

    test('a move that fails for another reason still reports it', () async {
      await expectLater(
        sweep(_denied),
        throwsA(
          isA<FileSystemException>().having(
            (e) => e is PathNotFoundException,
            'is PathNotFoundException',
            isFalse,
          ),
        ),
      );
    });
  });
}
