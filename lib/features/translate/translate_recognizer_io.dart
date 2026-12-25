import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ort_support.dart';
import '../../l10n/app_localizations.dart';
import '../../services/models/model_readiness.dart';
import '../../services/ocr/ocr_document.dart';
import '../../services/ocr/ocr_model_catalog.dart';
import '../../services/ocr/ocr_service.dart';

/// The recognizer seam (re-exported by `translate_recognizer.dart`).
///
/// This library is the ONLY place `translate_controller.dart` reaches
/// `ocr_service` (and, through the macOS ORT check, `dart:io`) from.

/// The recognizer's readiness: what is on disk, what is installing, and whether
/// this host can run it at all.
Future<ModelReadinessState> imageRecognizerReadiness(Ref ref) =>
    ref.read(ocrServiceProvider).readiness();

/// Recognizes [bytes] into positioned text lines.
///
/// A [korean] source reads with the Korean recognizer first (design §5.7).
Future<OcrDocument> recognizeImageDocument(
  Ref ref,
  Uint8List bytes, {
  Future<void>? cancel,
  bool korean = false,
}) => ref
    .read(ocrServiceProvider)
    .recognizeDocument(
      bytes,
      cancel: cancel,
      script: korean ? OcrScript.korean : OcrScript.auto,
    );

/// The sentence to show when [readiness] is not ready.
///
/// Image translation has no non-recognizer path (unlike the OCR tool, which can
/// fall back to a cloud vision model), so this names the cause rather than
/// showing a bare "unavailable" the user cannot act on. Damaged files and an
/// in-flight install each get their own sentence from the shared readiness copy,
/// so an image card and Translate's picker notice can never disagree about
/// what happened.
String imageRecognizerUnavailableMessage(
  AppLocalizations l10n,
  ModelReadinessState readiness,
) {
  final os = OrtSupport.currentMacOsVersion;
  return switch (readiness.readiness) {
    ModelReadiness.unsupported when os != null => l10n.ocrErrorUnsupportedOs(
      OrtSupport.requiredMacOsVersion,
      os,
    ),
    ModelReadiness.missing => l10n.translateErrorOcrUnavailable,
    _ => modelReadinessMessage(
      l10n,
      readiness,
      displayName: OcrModelCatalog.ppOcrV6.displayName,
    ),
  };
}
