import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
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

void main() {
  late Directory root;
  late AppDatabase db;
  late OcrModelManager manager;

  setUp(() {
    root = Directory.systemTemp.createTempSync('ocr-model-manager');
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    manager = OcrModelManager(ProviderRepo(db));
  });

  tearDown(() async {
    await db.close();
    if (root.existsSync()) await root.delete(recursive: true);
  });

  Future<void> createSized(String name, int bytes) async {
    final file = File(
      p.join(root.path, 'ocr_models', OcrModelCatalog.ppOcrV6.id, name),
    );
    await file.parent.create(recursive: true);
    final handle = await file.open(mode: FileMode.write);
    await handle.truncate(bytes);
    await handle.close();
  }

  test(
    'the package is installed only when all its exact files exist',
    () async {
      final model = OcrModelCatalog.ppOcrV6;
      for (final file in model.files.take(model.files.length - 1)) {
        await createSized(file.name, file.sizeBytes);
      }

      expect(await manager.isInstalled(model), isFalse);

      final last = model.files.last;
      await createSized(last.name, last.sizeBytes);
      expect(
        await manager.isInstalled(model),
        isFalse,
        reason: 'same-size files with unknown bytes must not be trusted',
      );
    },
  );

  // IMG-1 A (owner, 2026-11-21) replaced the PP-OCRv6 medium package with
  // the small one. The owner, 2026-11-24: "for the on-device models we
  // retired, do not delete them on launch, we should mark them as retired so
  // user can delete them by themselves". Asking about OCR deletes nothing
  // the manager does not own: Settings lists the rest (unused_ocr_models).
  group('a retired package stays until the user deletes it', () {
    final medium = p.join('ocr_models', 'pp-ocrv6-medium');
    final kept = [
      p.join(medium, 'ppocrv6_rec.onnx'),
      p.join('$medium.partial', 'ppocrv6_det.onnx.part'),
      p.join('$medium.download.3', 'ppocrv6_dict.txt'),
      p.join('$medium.replaced.2', 'ppocrv6_det.onnx'),
      // What builds before PP-OCRv6 left at the folder's top.
      p.join('ocr_models', 'ppocrv5_det.onnx'),
    ];

    Future<void> stageRetired() async {
      for (final name in kept) {
        final file = File(p.join(root.path, name));
        await file.parent.create(recursive: true);
        await file.writeAsBytes([1, 2, 3]);
      }
      await ProviderRepo(db).upsertDownload(
        const ModelDownload(
          modelId: 'pp-ocrv6-medium',
          downloadUrl: '',
          archiveFormat: 'files',
          extractSubpath: 'ocr_models/pp-ocrv6-medium',
          status: ModelDownloadStatus.ready,
        ),
      );
    }

    Future<void> expectKept() async {
      for (final name in kept) {
        expect(
          await File(p.join(root.path, name)).exists(),
          isTrue,
          reason: name,
        );
      }
      expect(await ProviderRepo(db).downloadFor('pp-ocrv6-medium'), isNotNull);
    }

    test('when Settings lists the OCR models', () async {
      await stageRetired();

      final catalog = await manager.catalog();

      await expectKept();
      expect(catalog.map((entry) => entry.model.id), [
        OcrModelCatalog.ppOcrV6.id,
      ]);
    });

    test('when readiness checks the package', () async {
      await stageRetired();

      final report = await manager.inspect(OcrModelCatalog.ppOcrV6);

      expect(report.state, OcrInstallState.absent);
      await expectKept();
    });

    test('when OCR resolves its files', () async {
      await stageRetired();

      expect(await manager.resolve(), isNull);
      await expectKept();
    });
  });

  test('a wrong-size file makes the whole package unavailable', () async {
    final model = OcrModelCatalog.ppOcrV6;
    for (final file in model.files) {
      await createSized(
        file.name,
        file.name == 'ppocrv6_rec.onnx' ? file.sizeBytes - 1 : file.sizeBytes,
      );
    }

    expect(await manager.isInstalled(model), isFalse);
    expect(await manager.resolve(), isNull);
  });

  test(
    'a complete staging directory is not visible before activation',
    () async {
      final model = OcrModelCatalog.ppOcrV6;
      for (final file in model.files) {
        final staged = File(
          p.join(root.path, 'ocr_models', '${model.id}.download', file.name),
        );
        await staged.parent.create(recursive: true);
        final handle = await staged.open(mode: FileMode.write);
        await handle.truncate(file.sizeBytes);
        await handle.close();
      }

      expect(await manager.isInstalled(model), isFalse);
    },
  );
}
