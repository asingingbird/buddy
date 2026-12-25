import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repos/repos_provider.dart';

/// Which engine the OCR tool uses to extract text.
enum OcrEngineKind {
  /// On-device PP-OCRv6 detection + recognition, grouped by the layout model.
  local,

  /// A vision-capable LLM reads + groups the text from the image.
  vision,
}

/// Persisted OCR-tool engine choice (defaults to local on-device OCR).
class OcrEngineNotifier extends Notifier<OcrEngineKind> {
  static const _key = 'ocr.engine';
  late Future<void> ready;

  @override
  OcrEngineKind build() {
    ready = Future.microtask(() async {
      final v = await ref.read(settingsRepoProvider).getString(_key);
      if (v == 'vision') state = OcrEngineKind.vision;
    });
    return OcrEngineKind.local;
  }

  Future<void> set(OcrEngineKind value) async {
    state = value;
    await ref.read(settingsRepoProvider).setString(_key, value.name);
  }
}

final ocrEngineProvider = NotifierProvider<OcrEngineNotifier, OcrEngineKind>(
  OcrEngineNotifier.new,
);

/// Persisted "providerId/modelId" of the vision model used by the OCR tool's
/// vision engine (separate from the Translate model). Null = none configured,
/// so the vision engine is unavailable.
class OcrVisionModelNotifier extends Notifier<String?> {
  static const _key = 'ocr.visionModel';

  @override
  String? build() {
    Future.microtask(() async {
      final v = await ref.read(settingsRepoProvider).getString(_key);
      if (v != null && v.isNotEmpty) state = v;
    });
    return null;
  }

  Future<void> set(String? value) async {
    state = value;
    final repo = ref.read(settingsRepoProvider);
    if (value == null || value.isEmpty) {
      await repo.remove(_key);
    } else {
      await repo.setString(_key, value);
    }
  }
}

final ocrVisionModelProvider =
    NotifierProvider<OcrVisionModelNotifier, String?>(
      OcrVisionModelNotifier.new,
    );
