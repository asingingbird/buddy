class OcrModelFile {
  const OcrModelFile({required this.name, required this.sizeBytes});

  final String name;
  final int sizeBytes;
}

class OcrModel {
  const OcrModel({
    required this.id,
    required this.displayName,
    required this.files,
    required this.version,
  });

  final String id;

  /// The name the catalog lists; what the package reads is described to
  /// the user in their language (`ocrModelPpOcrV6Summary`, TR-44.13 B).
  final String displayName;
  final List<OcrModelFile> files;
  final String version;

  int get sizeBytes => files.fold(0, (total, file) => total + file.sizeBytes);
}

abstract final class OcrModelCatalog {
  /// PP-OCRv6 small, with the PP-OCRv5 Korean recognizer and its dictionary
  /// (IMG-1 A and IMG-3 A, owner, 2026-11-21; docs/IMAGE_TRANSLATION_DESIGN.md
  /// §5.1, §5.7). It replaced the medium package (see [retired]).
  static const ppOcrV6 = OcrModel(
    id: 'pp-ocrv6-small',
    displayName: 'PP-OCRv6',
    version: 'v1',
    files: [
      OcrModelFile(name: 'ppocrv6_det.onnx', sizeBytes: 9880512),
      OcrModelFile(name: 'ppocrv6_rec.onnx', sizeBytes: 21159378),
      OcrModelFile(name: 'ppocrv6_dict.txt', sizeBytes: 74947),
      OcrModelFile(name: 'korean_rec.onnx', sizeBytes: 13418787),
      OcrModelFile(name: 'korean_dict.txt', sizeBytes: 47451),
    ],
  );

  /// Packages this catalog no longer offers, each with the id of the one
  /// that replaced it. Nothing reads them, and nothing deletes them for the
  /// user: an installed one stays on disk, listed under Unused models on disk
  /// in Settings with what replaced it, until the user deletes it there, as a
  /// retired speech model is (owner, 2026-11-24; `UnusedOcrModelStorage`).
  static const Map<String, String> retired = {
    'pp-ocrv6-medium': 'pp-ocrv6-small',
  };

  static const all = [ppOcrV6];

  /// The offered package with [id], if any.
  static OcrModel? byId(String id) {
    for (final model in all) {
      if (model.id == id) return model;
    }
    return null;
  }
}
