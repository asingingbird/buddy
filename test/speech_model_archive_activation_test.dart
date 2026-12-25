import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// Replacing an installed speech archive is a REPLACEMENT, not a delete
/// followed by a hopeful rename.
///
/// The old activation deleted the live extracted directory and THEN renamed
/// the freshly-extracted staging directory into its place. Between those two
/// steps there was a window with NO model installed at all: if the rename
/// failed (a cross-device move, a permission revoked mid-flight, a scanner
/// holding a handle open), the working model the user already had was gone —
/// a failed re-download destroyed the only copy instead of leaving it alone.
///
/// The manager now sets the old install ASIDE first (a rename, so no bytes
/// move), and only reclaims it once the new copy has been committed; a failed
/// commit puts the old copy straight back. These tests inject a failing
/// rename at the COMMIT step specifically, so the failure lands exactly where
/// the bug lived.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

/// A valid `.tar.bz2` archive with one top-level directory holding a single
/// file whose CONTENT is [marker] — so a test can tell which archive actually
/// landed on disk after extraction.
List<int> buildArchiveBytes({required String topDir, required String marker}) {
  final archive = Archive();
  final bytes = utf8.encode(marker);
  archive.addFile(ArchiveFile('$topDir/model.bin', bytes.length, bytes));
  final tarBytes = TarEncoder().encode(archive);
  return BZip2Encoder().encode(tarBytes);
}

/// A [MirrorResolver] that always resolves to one fixed URL/digest, so the
/// manager's real download path runs against [_FakeAdapter] instead of a
/// network.
class _FixedUrlResolver extends MirrorResolver {
  _FixedUrlResolver(this.url, this.bytes) : super();
  final String url;
  final List<int> bytes;

  @override
  Future<ResolvedDownload> resolveSingle({required String catalogId}) async =>
      ResolvedDownload(
        urls: [url],
        expectedBytes: bytes.length,
        sha256: sha256.convert(bytes).toString(),
      );
}

/// Serves fixed bytes for any request, standing in for a real mirror without a
/// network (flutter_test blocks real `HttpClient` traffic).
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.bytes);
  final List<int> bytes;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromBytes(bytes, 200);

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;
  late AppDatabase db;
  late ProviderRepo repo;

  const topDir = 'sherpa-test-archive';
  final model = SpeechModel(
    id: 'test-archive-model',
    kind: ModelKind.stt,
    family: 'test',
    displayName: 'Test Archive Model',
    summary: 'test',
    downloadUrl: 'https://example.invalid/$topDir.tar.bz2',
    sizeBytes: 0,
  );

  Directory installedDir() =>
      Directory('${support.path}/speech_models/$topDir');

  Directory speechModelsRoot() => Directory('${support.path}/speech_models');

  SpeechModelManager managerFor(
    List<int> archiveBytes, {
    SpeechDirectoryRename? renameDirectory,
  }) => SpeechModelManager(
    repo,
    resolver: _FixedUrlResolver('http://fixed/x.tar.bz2', archiveBytes),
    dio: Dio()..httpClientAdapter = _FakeAdapter(archiveBytes),
    renameDirectory: renameDirectory,
  );

  setUp(() {
    support = Directory.systemTemp.createTempSync('speech-archive-activation');
    PathProviderPlatform.instance = _FakePathProvider(support.path);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
  });

  tearDown(() async {
    await db.close();
    if (support.existsSync()) await support.delete(recursive: true);
  });

  test('a successful download replaces the previous install', () async {
    installedDir().createSync(recursive: true);
    File('${installedDir().path}/model.bin').writeAsStringSync('old-install');

    final archive = buildArchiveBytes(topDir: topDir, marker: 'new-install');
    final mgr = managerFor(archive);

    await mgr.download(model);

    expect(
      File('${installedDir().path}/model.bin').readAsStringSync(),
      'new-install',
    );
    // No leftover set-aside directory once the commit succeeds.
    final leftovers = speechModelsRoot()
        .listSync()
        .whereType<Directory>()
        .map((d) => d.uri.pathSegments.where((s) => s.isNotEmpty).last)
        .where((name) => name != topDir)
        .toList();
    expect(leftovers, isEmpty);
  });

  test('a download whose COMMIT rename fails leaves the previous install '
      'intact — never deleted, never lost', () async {
    installedDir().createSync(recursive: true);
    File('${installedDir().path}/model.bin').writeAsStringSync('old-install');

    final archive = buildArchiveBytes(topDir: topDir, marker: 'replacement');

    // The FIRST rename (setting the old install aside) must actually
    // happen — failing it instead would leave the original files
    // untouched trivially, without ever reaching the restore-on-failure
    // branch this test exists to exercise. Only the SECOND rename (the
    // commit: staging into place) fails, exactly as a cross-device
    // rename would.
    var renameCalls = 0;
    final mgr = managerFor(
      archive,
      renameDirectory: (from, toPath) async {
        renameCalls++;
        if (renameCalls == 2) {
          throw const FileSystemException('cross-device link not permitted');
        }
        await from.rename(toPath);
      },
    );

    await expectLater(mgr.download(model), throwsA(anything));

    expect(
      renameCalls,
      3,
      reason:
          'the set-aside, the failing commit, and the restore-back must '
          'all have run',
    );
    expect(
      File('${installedDir().path}/model.bin').readAsStringSync(),
      'old-install',
      reason:
          'a failed commit must restore the old install — the user must '
          'never be left with nothing after a failed re-download',
    );
    // Nothing else stranded behind: no orphaned set-aside, no orphaned
    // staging.
    final leftovers = speechModelsRoot()
        .listSync()
        .whereType<Directory>()
        .map((d) => d.uri.pathSegments.where((s) => s.isNotEmpty).last)
        .where((name) => name != topDir)
        .toList();
    expect(leftovers, isEmpty);
  });

  test('a FRESH install (nothing previously on disk) whose commit rename '
      'fails leaves nothing installed, cleanly', () async {
    final archive = buildArchiveBytes(topDir: topDir, marker: 'first');
    final mgr = managerFor(
      archive,
      renameDirectory: (from, toPath) async =>
          throw const FileSystemException('rename failed'),
    );

    await expectLater(mgr.download(model), throwsA(anything));

    expect(installedDir().existsSync(), isFalse);
    // A disk failure keeps the sha256-verified archive for Resume, which
    // extracts it again without fetching it (SPEECH-38 line 9).
    expect(
      speechModelsRoot().listSync().map(
        (e) => e.uri.pathSegments.where((s) => s.isNotEmpty).last,
      ),
      ['${model.id}.${model.family}.tar.bz2'],
      reason: 'no partial staging must be left behind either',
    );
    // The row counts the archive kept (SPEECH-51 line 1).
    expect((await repo.downloadFor(model.id))?.downloadedBytes, archive.length);
  });

  test('espeak-ng voice data is left out of new installs', () async {
    final modelBytes = utf8.encode('new-install');
    final voiceData = utf8.encode('phonemes');
    final archive = Archive()
      ..addFile(ArchiveFile('$topDir/model.bin', modelBytes.length, modelBytes))
      ..addFile(
        ArchiveFile(
          '$topDir/espeak-ng-data/phontab',
          voiceData.length,
          voiceData,
        ),
      );
    await managerFor(
      BZip2Encoder().encode(TarEncoder().encode(archive)),
    ).download(model);

    expect(
      Directory('${installedDir().path}/espeak-ng-data').existsSync(),
      isFalse,
    );
    expect(
      File('${installedDir().path}/model.bin').readAsStringSync(),
      'new-install',
    );
  });

  group('reclaiming the espeak-ng data of an older install', () {
    late Directory outside;
    final kokoro = SpeechModelCatalog.byId('sherpa-kokoro-multi-lang-v1_0')!;
    String kokoroPath() =>
        '${support.path}/${managerFor(const []).expectedSubpath(kokoro)}';

    /// An install made before sherpa-onnx 2.0 still carries the folder.
    Directory olderInstall(String path) {
      File('$path/espeak-ng-data/phontab')
        ..createSync(recursive: true)
        ..writeAsStringSync('phonemes');
      File('$path/model.onnx').writeAsStringSync('model');
      return Directory(path);
    }

    setUp(() => outside = Directory('${support.path}/outside'));

    test('removes it from the catalog folder only', () async {
      final install = olderInstall(kokoroPath());
      final unused = olderInstall('${speechModelsRoot().path}/kokoro-en-v0_19');

      await managerFor(const []).reconcileFromDisk();

      expect(Directory('${install.path}/espeak-ng-data').existsSync(), isFalse);
      expect(File('${install.path}/model.onnx').existsSync(), isTrue);
      expect(
        Directory('${unused.path}/espeak-ng-data').existsSync(),
        isTrue,
        reason: 'an unused model stays as it is until the user deletes it',
      );
    });

    test('leaves the target of a linked model folder alone', () async {
      final shared = olderInstall('${outside.path}/shared-kokoro');
      speechModelsRoot().createSync(recursive: true);
      Link(kokoroPath()).createSync(shared.path);

      await managerFor(const []).reconcileFromDisk();

      expect(
        File('${shared.path}/espeak-ng-data/phontab').existsSync(),
        isTrue,
        reason: 'the voice data belongs to whatever else uses that folder',
      );
    }, skip: Platform.isWindows ? 'needs POSIX symlinks' : false);

    test('only unlinks a linked espeak-ng-data folder', () async {
      final install = Directory(kokoroPath())..createSync(recursive: true);
      File('${outside.path}/voices/phontab')
        ..createSync(recursive: true)
        ..writeAsStringSync('phonemes');
      final data = Link('${install.path}/espeak-ng-data')
        ..createSync('${outside.path}/voices');

      await managerFor(const []).reconcileFromDisk();

      expect(
        FileSystemEntity.typeSync(data.path, followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(File('${outside.path}/voices/phontab').existsSync(), isTrue);
    }, skip: Platform.isWindows ? 'needs POSIX symlinks' : false);
  });

  // archive 4.6.0 stopped throwing on damaged data by default. The mirror's
  // sha256 is checked before extraction, and extraction verifying the archive
  // is the second guard; here the resolver vouches for the damaged bytes, so
  // only that guard stands between them and an install. Decoding leniently
  // would install whatever partial bytes survived. The payload spans several
  // 900 KB bzip2 blocks, like a real model: damage in a later block still
  // decodes to a plausible tar with one short or corrupted file, rather than
  // to nothing.
  final random = Random(7);
  final payload = List<int>.generate(2 << 20, (_) => random.nextInt(256));
  final valid = BZip2Encoder().encode(
    TarEncoder().encode(
      Archive()
        ..addFile(ArchiveFile('$topDir/model.bin', payload.length, payload)),
    ),
  );
  for (final (kind, damaged) in [
    ('truncated', valid.sublist(0, valid.length ~/ 2)),
    ('bit-flipped', List<int>.of(valid)..[valid.length * 9 ~/ 10] ^= 0xff),
  ]) {
    test('a $kind archive is refused and keeps the previous install', () async {
      installedDir().createSync(recursive: true);
      File('${installedDir().path}/model.bin').writeAsStringSync('old-install');

      await expectLater(managerFor(damaged).download(model), throwsA(anything));

      expect(
        File('${installedDir().path}/model.bin').readAsStringSync(),
        'old-install',
      );
      final leftovers = speechModelsRoot()
          .listSync()
          .map((e) => e.uri.pathSegments.where((s) => s.isNotEmpty).last)
          .where((name) => name != topDir)
          .toList();
      expect(leftovers, isEmpty);
    });
  }
}
