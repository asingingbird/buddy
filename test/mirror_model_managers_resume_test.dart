import 'dart:io';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'mirror_download_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase db;
  late DownloadFixture fixture;
  final originalHttp = HttpOverrides.current;
  final originalPaths = PathProviderPlatform.instance;

  setUp(() async {
    HttpOverrides.global = null;
    root = await Directory.systemTemp.createTemp('mirror_managers_');
    PathProviderPlatform.instance = DownloadPaths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    fixture = DownloadFixture(root, ProviderRepo(db));
    await fixture.start();
  });

  tearDown(() async {
    await fixture.close();
    await db.close();
    await root.delete(recursive: true);
    HttpOverrides.global = originalHttp;
    PathProviderPlatform.instance = originalPaths;
  });

  const ocr = OcrModel(
    id: 'ocr-resume-fixture',
    displayName: 'OCR fixture',
    files: [OcrModelFile(name: 'model.bin', sizeBytes: 65536)],
    version: 'v1',
  );

  OcrModelManager ocrManager() => OcrModelManager(
    fixture.repo,
    resolver: DownloadResolver(fixture.resolved),
    dio: Dio(),
  );

  test(
    'OCR resumes retained bytes when a new manager retries after cancel',
    () async {
      final manager = ocrManager();
      var cancelled = false;
      await manager.download(
        ocr,
        onProgress: (progress) {
          if (!cancelled && (progress.receivedBytes ?? 0) >= 8192) {
            cancelled = true;
            manager.cancel(ocr.id);
          }
        },
      );
      final part = File(
        '${root.path}/ocr_models/${ocr.id}.partial/model.bin.part',
      );
      final offset = await part.length();

      await ocrManager().download(ocr);

      final installed = File('${root.path}/ocr_models/${ocr.id}/model.bin');
      expect(fixture.ranges, [null, 'bytes=$offset-']);
      expect(
        sha256.convert(await installed.readAsBytes()),
        sha256.convert(fixture.bytes),
      );
    },
  );

  test('OCR delete removes partial metadata after cancellation', () async {
    final manager = ocrManager();
    var cancelled = false;
    await manager.download(
      ocr,
      onProgress: (progress) {
        if (!cancelled && (progress.receivedBytes ?? 0) >= 8192) {
          cancelled = true;
          manager.cancel(ocr.id);
        }
      },
    );
    final part = File(
      '${root.path}/ocr_models/${ocr.id}.partial/model.bin.part',
    );
    expect(await part.exists(), isTrue);
    expect(await File('${part.path}.json').exists(), isTrue);

    await manager.delete(ocr);

    expect(await part.exists(), isFalse);
    expect(await File('${part.path}.json').exists(), isFalse);
  });

  test('speech archives resume before verification and extraction', () async {
    await fixture.close();
    final random = Random(12);
    final modelBytes = List<int>.generate(65536, (_) => random.nextInt(256));
    final archive = Archive()
      ..addFile(ArchiveFile('speech-fixture/model.bin', 65536, modelBytes));
    final content = BZip2Encoder().encode(TarEncoder().encode(archive));
    fixture = DownloadFixture(root, ProviderRepo(db), content: content);
    await fixture.start();
    final model = SpeechModel(
      id: 'archive-fixture',
      kind: ModelKind.stt,
      family: 'test',
      displayName: 'Archive fixture',
      summary: 'test',
      sizeBytes: content.length,
    );
    var cancelled = false;
    await fixture.manager.download(
      model,
      onProgress: (progress) {
        if (!cancelled && (progress.receivedBytes ?? 0) >= 8192) {
          cancelled = true;
          fixture.manager.cancel(model.id);
        }
      },
    );
    final part = File(
      '${root.path}/speech_models/${model.id}.test.tar.bz2.part',
    );
    final offset = await part.length();

    await fixture.manager.download(model);

    final installed = File(
      '${root.path}/speech_models/speech-fixture/model.bin',
    );
    expect(fixture.ranges, [null, 'bytes=$offset-']);
    expect(await installed.readAsBytes(), modelBytes);
    expect(await File('${part.path}.json').exists(), isFalse);
  });
}
