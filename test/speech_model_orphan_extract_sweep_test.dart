import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// A `.<modelId>.extract.<timestamp>` staging directory survives a killed
/// process — the archive download's own cleanup only runs on a return path IT
/// controls, and a force-quit/OS-kill never reaches it. Nothing else in the
/// manager looked at `speech_models/` for entries that don't belong to any
/// catalog model, so the directory (a partially-extracted, tens-to-hundreds-MB
/// archive) survived forever: every later app restart, every catalog read, the
/// orphan just sat there.
///
/// [SpeechModelManager.reconcileFromDisk] (called from [SpeechModelManager.
/// catalog]) now sweeps these on every read — the same place disk state is
/// already reconciled against the DB, so a restart alone is enough to clean up
/// after a crash, with no explicit user action required.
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

  final model = SpeechModelCatalog.byId('sherpa-sensevoice-int8')!;

  Directory speechModelsRoot() => Directory('${support.path}/speech_models');

  Directory makeOrphanExtractDir({String suffix = '1000'}) {
    final dir = Directory(
      '${speechModelsRoot().path}/.${model.id}.extract.$suffix',
    );
    dir.createSync(recursive: true);
    File('${dir.path}/partial.bin').writeAsStringSync('half-extracted');
    return dir;
  }

  setUp(() {
    support = Directory.systemTemp.createTempSync('speech-orphan-extract');
    PathProviderPlatform.instance = _FakePathProvider(support.path);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    mgr = SpeechModelManager(repo);
  });
  tearDown(() async {
    await db.close();
    if (support.existsSync()) support.deleteSync(recursive: true);
  });

  test('an orphan extract dir from a killed process is removed by reconcile '
      '(simulating an app restart, with no explicit discard)', () async {
    final orphan = makeOrphanExtractDir();
    expect(orphan.existsSync(), isTrue, reason: 'setup sanity');

    // A fresh manager instance stands in for a restarted app: nothing in its
    // in-memory state knows about the old download, exactly as after a
    // process kill + relaunch.
    final restarted = SpeechModelManager(repo);
    await restarted.reconcileFromDisk();

    expect(
      orphan.existsSync(),
      isFalse,
      reason:
          'a leftover staging directory from a killed process must not '
          'survive a restart forever',
    );
  });

  test('catalog() also sweeps an orphan extract dir', () async {
    final orphan = makeOrphanExtractDir();

    await mgr.catalog();

    expect(orphan.existsSync(), isFalse);
  });

  test(
    'multiple orphan extract dirs for different models are all swept',
    () async {
      final other = SpeechModelCatalog.byId('sherpa-kokoro-multi-lang-v1_0')!;
      final orphanA = makeOrphanExtractDir(suffix: '1000');
      final orphanB = Directory(
        '${speechModelsRoot().path}/.${other.id}.extract.2000',
      )..createSync(recursive: true);

      await mgr.reconcileFromDisk();

      expect(orphanA.existsSync(), isFalse);
      expect(orphanB.existsSync(), isFalse);
    },
  );

  test(
    'an extract dir for a model that is CURRENTLY downloading is left alone',
    () async {
      // The sweep must not race a real in-flight extraction: the directory it
      // is writing into right now looks identical to an orphan from the
      // outside.
      final inFlight = makeOrphanExtractDir();
      mgr.debugTrackDownload(model.id);

      await mgr.reconcileFromDisk();

      expect(
        inFlight.existsSync(),
        isTrue,
        reason:
            'a genuinely in-flight extraction must not be swept out '
            'from under the download writing into it',
      );
    },
  );

  test('a legitimate installed model directory is never swept', () async {
    // Sanity: the sweep must only ever touch the DOT-prefixed `.extract.`
    // staging convention, never a real installed model directory (which is
    // NOT dot-prefixed).
    final installed = Directory('${support.path}/${mgr.expectedSubpath(model)}')
      ..createSync(recursive: true);
    File('${installed.path}/model.onnx').writeAsStringSync('x');

    await mgr.reconcileFromDisk();

    expect(installed.existsSync(), isTrue);
  });

  test(
    'reconcile is a no-op (and does not throw) with no orphans present',
    () async {
      await mgr.reconcileFromDisk();
      expect(speechModelsRoot().existsSync(), isFalse);
    },
  );
}
