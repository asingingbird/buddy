import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// Deciding, from disk alone, whether a model is really installed.
///
/// A cancelled download showed as downloaded. The cancel path does delete the
/// directory, but asynchronously — and a reconcile running in that window saw a
/// directory containing one half-written file and called it installed. The model
/// could then never load, and the UI offered no way to fix it: it looked done.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late SpeechModelManager manager;
  late Directory root;

  // A real catalog entry, so the manifest under test is the shipped one.
  final model = SpeechModelCatalog.byId('sherpa-qwen3-asr-1.7b')!;
  Directory modelDir() => Directory('${root.path}/speech_models/${model.id}');

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    root = Directory.systemTemp.createTempSync('models');
    PathProviderPlatform.instance = _FakePathProvider(root.path);
    db = AppDatabase(NativeDatabase.memory());
    manager = SpeechModelManager(ProviderRepo(db));
    modelDir().createSync(recursive: true);
  });
  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await db.close();
    root.deleteSync(recursive: true);
  });

  /// Makes a [bytes]-long file at [rel] inside the model's directory.
  ///
  /// Reconcile only compares sizes, so the file is given its length without
  /// writing gigabytes of zeros.
  void write(String rel, int bytes) {
    final f = File('${modelDir().path}/$rel')
      ..parent.createSync(recursive: true);
    f.openSync(mode: FileMode.write)
      ..truncateSync(bytes)
      ..closeSync();
  }

  Future<bool> reconciledAsInstalled() async {
    await manager.reconcileFromDisk();
    final entries = await manager.catalog();
    return entries.firstWhere((e) => e.model.id == model.id).isInstalled;
  }

  test('a complete install is recognised', () async {
    for (final f in model.files!) {
      write(f.relPath, f.sizeBytes);
    }

    expect(await reconciledAsInstalled(), isTrue);
  });

  test('a half-written weights file is NOT installed', () async {
    // The reported bug: cancel mid-download, and this is what is left behind.
    for (final f in model.files!) {
      write(f.relPath, f.relPath.endsWith('.onnx') ? 1024 : f.sizeBytes);
    }

    expect(
      await reconciledAsInstalled(),
      isFalse,
      reason: 'a truncated model would be shown as ready and never load',
    );
  });

  test('a missing manifest file is NOT installed', () async {
    write(model.files!.first.relPath, model.files!.first.sizeBytes);

    expect(await reconciledAsInstalled(), isFalse);
  });

  test('an empty directory is NOT installed', () async {
    expect(await reconciledAsInstalled(), isFalse);
  });

  test('an unrelated stray file does not count as an install', () async {
    // The old check accepted ANY file, so a leftover temp file was enough.
    write('.DS_Store', 12);

    expect(await reconciledAsInstalled(), isFalse);
  });

  test('an archive model still uses the non-empty check', () async {
    // Archive models extract to a layout the catalog does not enumerate, so
    // there is nothing to verify against — the old behaviour is all we have.
    final archive = SpeechModelCatalog.byId('sherpa-kokoro-multi-lang-v1_0')!;
    expect(archive.files, anyOf(isNull, isEmpty));
    // An archive extracts to a directory named after the ARCHIVE, not the model
    // id — expectedSubpath derives it from the download URL.
    Directory('${root.path}/${manager.expectedSubpath(archive)}')
      ..createSync(recursive: true)
      ..childFile('anything').writeAsStringSync('x');

    await manager.reconcileFromDisk();
    final entries = await manager.catalog();
    expect(
      entries.firstWhere((e) => e.model.id == archive.id).isInstalled,
      isTrue,
    );
  });
}

extension on Directory {
  File childFile(String name) => File('$path/$name');
}
