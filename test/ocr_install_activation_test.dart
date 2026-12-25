import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/services/models/mirror/mirror_manifest.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// Serves each requested model file from a local fake instead of a mirror, at
/// exactly the declared size, writing a per-download [marker] into the first
/// bytes so one install can be told from another.
class _FakeMirror implements HttpClientAdapter {
  _FakeMirror(this.sizeFor, {this.marker = 'served'});

  final int Function(String relPath) sizeFor;
  String marker;
  var requests = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    final name = p.basename(options.uri.path);
    final size = sizeFor(name);
    final head = '$marker:$name'.codeUnits;
    final bytes = List<int>.filled(size, 0);
    bytes.setRange(0, head.length.clamp(0, size), head);
    return ResponseBody.fromBytes(bytes, 200);
  }

  @override
  void close({bool force = false}) {}
}

/// Replacing an installed OCR package is a REPLACEMENT, not a delete followed by
/// a hopeful copy.
///
/// The old activation deleted the live install and then moved the staging
/// directory into its place. Those are two operations, and everything in between
/// is a window where the user has NO model: if the move fails — a cross-device
/// rename (staging and install can land on different volumes once external or
/// relocated app storage is involved), a permission revoked mid-flight, a
/// scanner holding the directory open on Windows — the working model the user
/// already had is gone, and the download that was supposed to improve things has
/// destroyed the only copy. A failed re-download must leave the previous install
/// exactly as it was.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late AppDatabase db;

  final model = OcrModelCatalog.ppOcrV6;
  final manifest = kMirroredArtifacts[model.id]!;

  setUp(() {
    root = Directory.systemTemp.createTempSync('ocr-activation');
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    if (root.existsSync()) await root.delete(recursive: true);
  });

  Directory installDir() =>
      Directory(p.join(root.path, 'ocr_models', model.id));

  int declaredSize(String relPath) =>
      model.files.firstWhere((file) => file.name == relPath).sizeBytes;

  /// Reads the marker a file carries, so an install can be identified.
  Future<String> markerOf(File file) async {
    final head = await file.openRead(0, 64).first;
    return String.fromCharCodes(head).split(':').first;
  }

  /// A digest that vouches for whatever the fake mirror served under [marker],
  /// so a download verifies without needing bytes that hash to the real
  /// manifest.
  OcrFileDigest digestTrusting(String Function() marker) => (File file) async {
    final name = p.basename(file.path).replaceFirst(RegExp(r'\.part$'), '');
    final expected = manifest.files
        .where((entry) => entry.relPath == name)
        .firstOrNull;
    if (expected == null) return 'unknown';
    return (await markerOf(file)) == marker()
        ? expected.sha256
        : 'digest-mismatch';
  };

  /// Stages a complete, verifying install carrying [marker] directly on disk.
  Future<void> preinstall(String marker) async {
    for (final spec in model.files) {
      final file = File(p.join(installDir().path, spec.name));
      await file.parent.create(recursive: true);
      final handle = await file.open(mode: FileMode.write);
      await handle.truncate(spec.sizeBytes);
      await handle.setPosition(0);
      await handle.writeString('$marker:${spec.name}');
      await handle.close();
    }
  }

  test('a download whose activation fails leaves the previous install '
      'intact', () async {
    var trusted = 'installed-v1';
    await preinstall(trusted);

    final mirror = _FakeMirror(declaredSize, marker: 'replacement');
    // The FIRST rename (setting the old install aside) must actually happen —
    // failing it instead would leave the original files untouched trivially,
    // without ever reaching the restore-on-failure branch this test exists to
    // exercise. Only the SECOND rename (the commit: staging into place) fails,
    // exactly as a cross-device rename would, so the manager must put the
    // set-aside copy back.
    var renameCalls = 0;
    final manager = OcrModelManager(
      ProviderRepo(db),
      dio: Dio()..httpClientAdapter = mirror,
      digest: digestTrusting(() => trusted),
      renameDirectory: (from, toPath) async {
        renameCalls++;
        if (renameCalls == 2) {
          throw const FileSystemException('cross-device link not permitted');
        }
        await from.rename(toPath);
      },
    );

    // The downloaded copy is what verification vouches for during the transfer.
    trusted = 'replacement';
    await expectLater(manager.download(model), throwsA(isA<Object>()));

    // Back to trusting the copy that was already installed, so the assertion
    // below is about the FILES rather than about which digest is blessed.
    trusted = 'installed-v1';
    expect(
      await installDir().exists(),
      isTrue,
      reason:
          'the working install must survive a failed activation — deleting it '
          'first leaves the user with no model at all',
    );
    for (final spec in model.files) {
      final file = File(p.join(installDir().path, spec.name));
      expect(await file.exists(), isTrue, reason: spec.name);
      expect(await markerOf(file), 'installed-v1', reason: spec.name);
    }
    expect(
      (await manager.inspect(model)).isInstalled,
      isTrue,
      reason: 'the surviving install must still verify',
    );
  });

  test('a failed activation leaves no staging or set-aside debris', () async {
    await preinstall('installed-v1');
    var trusted = 'installed-v1';

    // As above: the set-aside rename must succeed so the restore-and-clean-up
    // branch is the one actually exercised. Only the commit rename fails.
    var renameCalls = 0;
    final manager = OcrModelManager(
      ProviderRepo(db),
      dio: Dio()..httpClientAdapter = _FakeMirror(declaredSize, marker: 'next'),
      digest: digestTrusting(() => trusted),
      renameDirectory: (from, toPath) async {
        renameCalls++;
        if (renameCalls == 2) {
          throw const FileSystemException('rename failed');
        }
        await from.rename(toPath);
      },
    );

    trusted = 'next';
    await expectLater(manager.download(model), throwsA(isA<Object>()));
    trusted = 'installed-v1';

    final leftovers = Directory(p.join(root.path, 'ocr_models'))
        .listSync()
        .whereType<Directory>()
        .map((entry) => p.basename(entry.path))
        .where((name) => name != model.id)
        .toList();
    expect(
      leftovers,
      isEmpty,
      reason:
          'a failed install must not strand a staging or set-aside copy of a '
          '45 MB package on the user\'s disk',
    );
  });

  test('a successful download replaces the previous install', () async {
    await preinstall('installed-v1');
    var trusted = 'installed-v1';
    expect(
      await markerOf(File(p.join(installDir().path, 'ppocrv6_det.onnx'))),
      'installed-v1',
    );

    final manager = OcrModelManager(
      ProviderRepo(db),
      dio: Dio()
        ..httpClientAdapter = _FakeMirror(declaredSize, marker: 'installed-v2'),
      digest: digestTrusting(() => trusted),
    );

    trusted = 'installed-v2';
    expect(await manager.download(model), OcrDownloadOutcome.installed);

    for (final spec in model.files) {
      expect(
        await markerOf(File(p.join(installDir().path, spec.name))),
        'installed-v2',
        reason: spec.name,
      );
    }
    expect((await manager.inspect(model)).isInstalled, isTrue);

    final leftovers = Directory(p.join(root.path, 'ocr_models'))
        .listSync()
        .whereType<Directory>()
        .map((entry) => p.basename(entry.path))
        .where((name) => name != model.id)
        .toList();
    expect(leftovers, isEmpty, reason: 'the old copy must be reclaimed');
  });

  // SET-49 line 5: the set-aside copy is deleted after the commit, and a
  // delete that failed (a locked handle, a scanner) or a quit between the two
  // renames left one with another operation number, which a later download
  // never looked for.
  List<String> setAsides() => Directory(p.join(root.path, 'ocr_models'))
      .listSync()
      .whereType<Directory>()
      .map((entry) => p.basename(entry.path))
      .where((name) => name.startsWith('${model.id}.replaced.'))
      .toList();

  Future<void> leaveSetAside(int operation) async {
    final file = File(
      p.join(root.path, 'ocr_models', '${model.id}.replaced.$operation', 'x'),
    );
    await file.parent.create(recursive: true);
    await file.writeAsString('old copy');
  }

  test(
    'the next download reclaims a set-aside copy an earlier delete left',
    () async {
      await preinstall('installed-v1');
      await leaveSetAside(7);
      final manager = OcrModelManager(
        ProviderRepo(db),
        dio: Dio()
          ..httpClientAdapter = _FakeMirror(
            declaredSize,
            marker: 'installed-v2',
          ),
        digest: digestTrusting(() => 'installed-v2'),
      );

      expect(await manager.download(model), OcrDownloadOutcome.installed);
      expect(setAsides(), isEmpty);
      expect((await manager.inspect(model)).isInstalled, isTrue);
    },
  );

  test('a download reclaims the set-aside copy a quit between the renames '
      'left with no install', () async {
    await leaveSetAside(3);
    final manager = OcrModelManager(
      ProviderRepo(db),
      dio: Dio()
        ..httpClientAdapter = _FakeMirror(declaredSize, marker: 'fresh'),
      digest: digestTrusting(() => 'fresh'),
    );

    expect(await manager.download(model), OcrDownloadOutcome.installed);
    expect(setAsides(), isEmpty);
    expect((await manager.inspect(model)).isInstalled, isTrue);
  });

  test('a fresh install (nothing previously on disk) still works', () async {
    final manager = OcrModelManager(
      ProviderRepo(db),
      dio: Dio()
        ..httpClientAdapter = _FakeMirror(declaredSize, marker: 'fresh'),
      digest: digestTrusting(() => 'fresh'),
    );

    expect(await manager.download(model), OcrDownloadOutcome.installed);
    expect((await manager.inspect(model)).isInstalled, isTrue);
  });

  test('a download that fails mid-transfer leaves the previous install '
      'intact', () async {
    await preinstall('installed-v1');
    var trusted = 'installed-v1';

    // Serves the wrong size, so verification rejects it before activation.
    final manager = OcrModelManager(
      ProviderRepo(db),
      dio: Dio()
        ..httpClientAdapter = _FakeMirror((_) => 1, marker: 'truncated'),
      digest: digestTrusting(() => trusted),
    );

    await expectLater(manager.download(model), throwsA(isA<Object>()));

    expect((await manager.inspect(model)).isInstalled, isTrue);
    for (final spec in model.files) {
      expect(
        await markerOf(File(p.join(installDir().path, spec.name))),
        'installed-v1',
        reason: spec.name,
      );
    }
  });

  test('a pause while the previous install is being set aside restores it '
      'and retains resumable bytes until Stop', () async {
    var trusted = 'installed-v1';
    await preinstall(trusted);

    late OcrModelManager manager;
    // Cancels the instant the OLD install has been set aside — the exact
    // window activation was silently ignoring a pending cancel in. The rename
    // still completes for real, so the manager reaches its own cancellation
    // check with the set-aside copy genuinely on disk, exactly as it would in
    // production.
    var renameCalls = 0;
    manager = OcrModelManager(
      ProviderRepo(db),
      dio: Dio()
        ..httpClientAdapter = _FakeMirror(declaredSize, marker: 'replacement'),
      digest: digestTrusting(() => trusted),
      renameDirectory: (from, toPath) async {
        renameCalls++;
        await from.rename(toPath);
        if (renameCalls == 1) manager.cancel(model.id);
      },
    );

    trusted = 'replacement';
    final outcome = await manager.download(model);
    trusted = 'installed-v1';

    expect(
      outcome,
      OcrDownloadOutcome.cancelled,
      reason:
          'a cancel pressed mid-activation must be honored, not silently '
          'ignored while the install completes anyway',
    );
    // Only the set-aside rename and its restore happened — never the commit.
    expect(renameCalls, 2);
    for (final spec in model.files) {
      final file = File(p.join(installDir().path, spec.name));
      expect(await file.exists(), isTrue, reason: spec.name);
      expect(
        await markerOf(file),
        'installed-v1',
        reason: '$spec.name — the cancelled replacement must not land',
      );
    }
    expect((await manager.inspect(model)).isInstalled, isTrue);
    final partial = Directory('${installDir().path}.partial');
    expect(await partial.exists(), isTrue);
    for (final spec in model.files) {
      final file = File(p.join(partial.path, spec.name));
      expect(await file.length(), spec.sizeBytes, reason: spec.name);
      expect(await markerOf(file), 'replacement', reason: spec.name);
    }
    final leftovers = Directory(p.join(root.path, 'ocr_models'))
        .listSync()
        .whereType<Directory>()
        .map((entry) => p.basename(entry.path))
        .where((name) => name != model.id)
        .toList();
    expect(leftovers, [
      '${model.id}.partial',
    ], reason: 'Pause retains verified bytes, not staging or set-aside debris');

    // The coordinator's destructive Stop routes to delete after the cancelled
    // transfer settles; unlike Pause, it discards the resumable copy too.
    await manager.delete(model);
    expect(await partial.exists(), isFalse);
    expect(await installDir().exists(), isFalse);
    expect(await ProviderRepo(db).downloadFor(model.id), isNull);
    expect(
      Directory(p.join(root.path, 'ocr_models')).listSync(),
      isEmpty,
      reason: 'Stop must remove retained bytes and all activation debris',
    );
  });

  test('a failure to reclaim the replaced copy AFTER a successful commit '
      'does not turn the activation into a reported failure', () async {
    await preinstall('installed-v1');
    var trusted = 'installed-v1';

    final manager = OcrModelManager(
      ProviderRepo(db),
      dio: Dio()
        ..httpClientAdapter = _FakeMirror(declaredSize, marker: 'installed-v2'),
      digest: digestTrusting(() => trusted),
      // The commit itself succeeds; only reclaiming the now-dead set-aside
      // copy fails — a locked handle or a scanner holding it open, which must
      // stay a leftover directory, not a reported install failure over an
      // install that is already live and correct.
      deleteDirectory: (dir) async =>
          throw const FileSystemException('directory is in use'),
    );

    trusted = 'installed-v2';
    final outcome = await manager.download(model);

    expect(
      outcome,
      OcrDownloadOutcome.installed,
      reason:
          'the new package is already correctly in place; a housekeeping '
          'failure reclaiming the old copy must not be reported as an '
          'activation failure',
    );
    for (final spec in model.files) {
      expect(
        await markerOf(File(p.join(installDir().path, spec.name))),
        'installed-v2',
        reason: spec.name,
      );
    }
    expect((await manager.inspect(model)).isInstalled, isTrue);
  });
}
