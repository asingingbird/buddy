import 'dart:io';

import 'package:buddy/services/models/mirror/mirror_manifest.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // PP-OCRv6 small with the PP-OCRv5 Korean recognizer (IMG-1 A and IMG-3 A,
  // owner, 2026-11-21), replacing the medium package.
  test('OCR is one model package containing all five runtime files', () {
    expect(OcrModelCatalog.all, hasLength(1));
    final model = OcrModelCatalog.all.single;
    expect(model.id, 'pp-ocrv6-small');
    expect(model.displayName, 'PP-OCRv6');
    expect(model.files.map((file) => file.name).toSet(), {
      'ppocrv6_det.onnx',
      'ppocrv6_rec.onnx',
      'ppocrv6_dict.txt',
      'korean_rec.onnx',
      'korean_dict.txt',
    });
    expect(model.sizeBytes, 44581075);
  });

  test('the medium package is retired, replaced by small, and the offered '
      'one is not retired', () {
    expect(
      OcrModelCatalog.retired['pp-ocrv6-medium'],
      OcrModelCatalog.ppOcrV6.id,
    );
    for (final model in OcrModelCatalog.all) {
      expect(OcrModelCatalog.retired, isNot(contains(model.id)));
    }
    for (final replacement in OcrModelCatalog.retired.values) {
      expect(OcrModelCatalog.byId(replacement), isNotNull, reason: replacement);
    }
    expect(kMirroredArtifacts, isNot(contains('pp-ocrv6-medium')));
  });

  test('the package is downloadable from a verified mirror manifest', () {
    final mirrored = kMirroredArtifacts[OcrModelCatalog.ppOcrV6.id]!;
    expect(
      {for (final file in mirrored.files) file.relPath: file.sizeBytes},
      {
        for (final file in OcrModelCatalog.ppOcrV6.files)
          file.name: file.sizeBytes,
      },
    );
    expect(mirrored.files.every((file) => file.sha256.length == 64), isTrue);
  });

  test('large OCR files are not bundled into the application', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    for (final file in OcrModelCatalog.ppOcrV6.files) {
      expect(pubspec, isNot(contains(file.name)));
    }
  });
}
