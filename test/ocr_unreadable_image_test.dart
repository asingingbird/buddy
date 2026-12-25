import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_engine.dart';
import 'package:buddy/services/ocr/ocr_errors.dart';
import 'package:buddy/services/ocr/ocr_frame.dart';
import 'package:buddy/services/ocr/ocr_isolate.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';

/// Review 2026-11-23: a picture neither decoder could read came back as one
/// with no text ("No text found"), and Translate kept that as its OCR.
void main() {
  final garbage = Uint8List.fromList(List.filled(64, 7));

  test('the engine says a picture cannot be read, before loading a model', () {
    final ocr = OcrEngine(detPath: 'none', recPath: 'none', dict: const []);
    expect(
      () => ocr.recognizeDocument(garbage),
      throwsA(isA<OcrUnreadableImageException>()),
    );
  });

  test('both tools say so, and that OCR cannot run when it cannot', () {
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(
      describeError(
        l10n,
        const OcrUnreadableImageException(),
        context: ErrorContext.tool,
      ),
      l10n.translateErrorUnreadable,
    );
    expect(
      describeError(
        l10n,
        const OcrUnavailableException(),
        context: ErrorContext.tool,
      ),
      l10n.ocrErrorOcrUnavailable,
    );
  });

  final modelDir = Platform.environment['BUDDY_OCR_MODEL_DIR'];
  test('the worker says it across the isolate', () async {
    final worker = await OcrIsolate.spawn(
      detPath: '$modelDir/ppocrv6_det.onnx',
      recPath: '$modelDir/ppocrv6_rec.onnx',
      dict: File('$modelDir/ppocrv6_dict.txt').readAsLinesSync(),
    );
    addTearDown(worker.dispose);
    await expectLater(
      worker.recognizeDocument(OcrEncodedImage(garbage)),
      throwsA(isA<OcrUnreadableImageException>()),
    );
  }, skip: modelDir == null);
}
