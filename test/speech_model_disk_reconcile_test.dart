import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// A speech model whose files are already on disk must read as INSTALLED, not
/// offer a re-download.
///
/// Install state was taken purely from the `model_downloads` row, so files
/// present on disk with no `ready` row — a restored backup, or files copied into
/// the app-support dir out of band — showed a Download button over data that was
/// already there. The manager now reconciles from disk: the files are the source
/// of truth, the row is a cache of them.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;
  late AppDatabase db;
  late ProviderRepo repo;
  late SpeechModelManager mgr;

  setUp(() {
    support = Directory.systemTemp.createTempSync('speechrec');
    PathProviderPlatform.instance = _FakePathProvider(support.path);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    mgr = SpeechModelManager(repo);
  });
  tearDown(() async {
    await db.close();
    if (support.existsSync()) support.deleteSync(recursive: true);
  });

  /// Lays a model's files down where it would extract to, with one real file so
  /// the dir is non-empty.
  void placeOnDisk(SpeechModel m) {
    final dir = Directory('${support.path}/${mgr.expectedSubpath(m)}');
    dir.createSync(recursive: true);
    File('${dir.path}/model.onnx').writeAsStringSync('x');
  }

  SpeechModel model(String id) => SpeechModelCatalog.byId(id)!;

  test('expectedSubpath matches what a real download records', () {
    // Cross-checked against the on-device rows from the shipped app.
    expect(
      mgr.expectedSubpath(model('sherpa-kokoro-multi-lang-v1_0')),
      'speech_models/kokoro-multi-lang-v1_0',
    );
    expect(
      mgr.expectedSubpath(model('sherpa-sensevoice-int8')),
      'speech_models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17',
    );
  });

  test('files on disk with no row become a ready, installed model', () async {
    final m = model('sherpa-sensevoice-int8');
    expect(await repo.downloadFor(m.id), isNull); // no row yet
    placeOnDisk(m);

    await mgr.reconcileFromDisk();

    final d = await repo.downloadFor(m.id);
    expect(d, isNotNull);
    expect(d!.isReady, isTrue);
    expect(d.extractSubpath, mgr.expectedSubpath(m));
    // And it resolves to the real directory.
    expect(await mgr.installedDirFor(m.id), isNotNull);
  });

  test(
    'catalog() reports a disk-present model as installed (Download hidden)',
    () async {
      final m = model('sherpa-kokoro-multi-lang-v1_0');
      placeOnDisk(m);

      final entries = await mgr.catalog();
      final entry = entries.firstWhere((e) => e.model.id == m.id);
      expect(
        entry.download?.isReady ?? false,
        isTrue,
        reason: 'a model whose files are on disk must not offer a re-download',
      );
    },
  );

  test('an EMPTY expected dir is not mistaken for an install', () async {
    final m = model('sherpa-kokoro-multi-lang-v1_0');
    Directory(
      '${support.path}/${mgr.expectedSubpath(m)}',
    ).createSync(recursive: true);

    await mgr.reconcileFromDisk();

    expect(await repo.downloadFor(m.id), isNull);
  });

  test('reconcile does not disturb a genuine in-progress download', () async {
    final m = model('sherpa-kokoro-multi-lang-v1_0');
    await repo.upsertDownload(
      ModelDownload(
        modelId: m.id,
        downloadUrl: m.downloadUrl,
        status: ModelDownloadStatus.downloading,
        downloadedBytes: 100,
      ),
    );
    // No files on disk yet.

    await mgr.reconcileFromDisk();

    final d = await repo.downloadFor(m.id);
    expect(
      d!.status,
      ModelDownloadStatus.downloading,
      reason: 'an in-flight download must not be flipped to ready',
    );
  });

  test('a nonexistent dir leaves the model uninstalled', () async {
    await mgr.reconcileFromDisk();
    for (final m in SpeechModelCatalog.all) {
      expect(await repo.downloadFor(m.id), isNull);
    }
  });

  // SPEECH-57 line 4: a ready row whose folder is gone kept reading
  // Installed (Delete only) while dictation failed with "Failed to locate
  // STT model files" and Read asked to download a voice.
  group('a ready row whose folder is gone', () {
    Future<void> readyRow(SpeechModel m) => repo.upsertDownload(
      ModelDownload(
        modelId: m.id,
        downloadUrl: m.downloadUrl,
        extractSubpath: mgr.expectedSubpath(m),
        status: ModelDownloadStatus.ready,
      ),
    );
    final sense = model('sherpa-sensevoice-int8');
    final kokoro = model('sherpa-kokoro-multi-lang-v1_0');

    test('is dropped, so the model offers Download', () async {
      await readyRow(sense);
      await readyRow(kokoro);

      final entries = await mgr.catalog();

      for (final m in [sense, kokoro]) {
        final entry = entries.firstWhere((e) => e.model.id == m.id);
        expect(entry.isInstalled, isFalse, reason: m.id);
        expect(await repo.downloadFor(m.id), isNull, reason: m.id);
        expect(await mgr.installedDirFor(m.id), isNull, reason: m.id);
      }
    });

    test('is kept while its folder is there', () async {
      placeOnDisk(sense);
      await readyRow(sense);

      final entries = await mgr.catalog();

      expect(
        entries.firstWhere((e) => e.model.id == sense.id).isInstalled,
        isTrue,
      );
      expect((await repo.downloadFor(sense.id))!.isReady, isTrue);
    });

    test('is left alone while a download of it runs', () async {
      await readyRow(sense);
      mgr.debugTrackDownload(sense.id);

      await mgr.reconcileFromDisk();

      expect((await repo.downloadFor(sense.id))!.isReady, isTrue);
    });
  });
}
