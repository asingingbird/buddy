import 'dart:typed_data';

import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:flutter_test/flutter_test.dart';

/// The OCR tool holding one card, as it showed one picture before it kept a
/// history (owner, 2026-11-23): tests written for that view build it so.
OcrToolState ocrToolStateOf({
  Uint8List? imageBytes,
  String imageMime = 'image/png',
  List<List<String>> blocks = const [],
  OcrDocument? document,
  OcrPhase phase = OcrPhase.idle,
  String? error,
  FinishReason? finishReason,
  bool thinkingUsedOutputLimit = false,
  ModelReadinessState? modelReadiness,
  String id = 'card',
  String? attachmentId,
}) => OcrToolState(
  entries: [
    OcrEntry(
      id: id,
      attachmentId: attachmentId,
      imageBytes: imageBytes,
      imageMime: imageMime,
      blocks: blocks,
      document: document,
      phase: phase,
      error: error,
      finishReason: finishReason,
      thinkingUsedOutputLimit: thinkingUsedOutputLimit,
      modelReadiness: modelReadiness,
    ),
  ],
);

/// Lets the OCR tool's history writes finish on real time before a widget
/// test ends: a write a card's run queued under the test's clock otherwise
/// holds the database open past it.
Future<void> settleOcrHistory(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 50)),
  );
  await tester.pump();
}
