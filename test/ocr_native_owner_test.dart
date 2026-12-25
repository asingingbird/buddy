import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:buddy/services/ocr/ocr_engine.dart';
import 'package:buddy/services/ocr/ocr_frame.dart';
import 'package:buddy/services/ocr/ocr_isolate.dart';
import 'package:buddy/services/ocr/ocr_run.dart';
import 'package:dart_onnx/dart_onnx.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

void main() {
  final modelDir = Platform.environment['BUDDY_OCR_MODEL_DIR'];
  final enabled = modelDir != null;
  test(
    'native tensor inputs and outputs are disposed even when decoding throws',
    () {
      final environment = DartONNX();
      final session = DartONNXSession.fromFile(
        environment,
        'packages/dart_onnx/test/assets/models/identity.onnx',
      );
      final input = DartONNXTensor.float32(
        data: Float32List.fromList([1, 2, 3, 4]),
        shape: [1, 2, 2],
      );
      DartONNXTensor? output;
      try {
        expect(
          () => decodeOcrRun(session, {session.inputNames.single: input}, (
            outputs,
          ) {
            output = outputs.values.single;
            expect(output!.data, [1, 2, 3, 4]);
            throw StateError('decode failed');
          }),
          throwsStateError,
        );
        expect(() => input.pointer, throwsStateError);
        expect(() => output!.pointer, throwsStateError);
      } finally {
        session.dispose();
        environment.dispose();
      }
    },
    skip: !enabled,
  );

  test(
    'disposing an active OCR tool run promptly releases native models',
    () async {
      final worker = await OcrIsolate.spawn(
        detPath: '$modelDir/ppocrv6_det.onnx',
        recPath: '$modelDir/ppocrv6_rec.onnx',
        dict: File('$modelDir/ppocrv6_dict.txt').readAsLinesSync(),
      );
      final page = image.Image(width: 1080, height: 8000);
      image.fill(page, color: image.ColorRgb8(255, 255, 255));
      for (var row = 0; row < 198; row++) {
        image.drawString(
          page,
          'Hello world line $row',
          font: image.arial24,
          x: 40,
          y: 30 + row * 40,
          color: image.ColorRgb8(0, 0, 0),
        );
      }
      try {
        final pending = worker.recognizeDocument(
          OcrEncodedImage(image.encodePng(page)),
        );
        final rejected = expectLater(
          pending,
          throwsA(isA<OcrWorkerDisposedException>()),
        );
        await Future<void>.delayed(const Duration(milliseconds: 250));
        worker.dispose();
        await rejected;
        await worker.released.timeout(const Duration(seconds: 3));
      } finally {
        worker.dispose();
      }
    },
    skip: !enabled,
  );

  test('real worker reads a decoded frame as it reads the bytes', () async {
    final worker = await OcrIsolate.spawn(
      detPath: '$modelDir/ppocrv6_det.onnx',
      recPath: '$modelDir/ppocrv6_rec.onnx',
      dict: File('$modelDir/ppocrv6_dict.txt').readAsLinesSync(),
    );
    final page = image.Image(width: 900, height: 240, numChannels: 4);
    image.fill(page, color: image.ColorRgba8(255, 255, 255, 255));
    for (final (row, text) in ['Open the settings', 'Save the file'].indexed) {
      image.drawString(
        page,
        text,
        font: image.arial48,
        x: 40,
        y: 30 + row * 90,
        color: image.ColorRgba8(0, 0, 0, 255),
      );
    }
    try {
      final fromBytes = await worker.recognizeDocument(
        OcrEncodedImage(image.encodePng(page)),
      );
      final fromFrame = await worker.recognizeDocument(
        OcrFrame(
          width: page.width,
          height: page.height,
          rgba: TransferableTypedData.fromList([page.getBytes()]),
        ),
      );
      expect(fromBytes.lines.map((l) => l.text), [
        'Open the settings',
        'Save the file',
      ]);
      expect(
        [for (final l in fromFrame.lines) l.text],
        [for (final l in fromBytes.lines) l.text],
      );
      expect(
        [for (final l in fromFrame.lines) l.rect],
        [for (final l in fromBytes.lines) l.rect],
      );
    } finally {
      worker.dispose();
    }
  }, skip: !enabled);

  test(
    'real worker cancels one long OCR request and completes its neighbour',
    () async {
      final worker = await OcrIsolate.spawn(
        detPath: '$modelDir/ppocrv6_det.onnx',
        recPath: '$modelDir/ppocrv6_rec.onnx',
        dict: File('$modelDir/ppocrv6_dict.txt').readAsLinesSync(),
      );
      final page = image.Image(width: 1080, height: 8000);
      image.fill(page, color: image.ColorRgb8(255, 255, 255));
      for (var row = 0; row < 198; row++) {
        image.drawString(
          page,
          'Hello world line $row',
          font: image.arial24,
          x: 40,
          y: 30 + row * 40,
          color: image.ColorRgb8(0, 0, 0),
        );
      }
      final bytes = image.encodePng(page);
      final cancel = Completer<void>();
      try {
        final first = worker.recognizeDocument(
          OcrEncodedImage(bytes),
          cancel: cancel.future,
        );
        final rejected = expectLater(first, throwsStateError);
        final small = image.copyCrop(
          page,
          x: 0,
          y: 0,
          width: 1080,
          height: 200,
        );
        final second = worker.recognizeDocument(
          OcrEncodedImage(image.encodePng(small)),
        );
        await Future<void>.delayed(const Duration(milliseconds: 250));
        cancel.complete();
        await rejected;
        expect((await second).lines, isNotEmpty);
        expect(worker.isAlive, isTrue);
      } finally {
        worker.dispose();
      }
    },
    skip: !enabled,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    '1080x8000 real OCR recall and peak memory',
    () {
      final engine = OcrEngine(
        detPath: '$modelDir/ppocrv6_det.onnx',
        recPath: '$modelDir/ppocrv6_rec.onnx',
        dict: File('$modelDir/ppocrv6_dict.txt').readAsLinesSync(),
      );
      final page = image.Image(width: 1080, height: 8000);
      image.fill(page, color: image.ColorRgb8(255, 255, 255));
      for (var row = 0; row < 198; row++) {
        image.drawString(
          page,
          'Hello world line $row',
          font: image.arial24,
          x: 40,
          y: 30 + row * 40,
          color: image.ColorRgb8(0, 0, 0),
        );
      }
      final bytes = image.encodePng(page);
      engine.prewarm();
      final before = ProcessInfo.currentRss;
      final watch = Stopwatch()..start();
      try {
        final result = engine.recognizeDocument(bytes);
        watch.stop();
        stdout.writeln(
          'OCR_MEASUREMENT lines=${result.lines.length}/198 ms=${watch.elapsedMilliseconds} rssBefore=$before peakRss=${ProcessInfo.maxRss}',
        );
        expect(result.lines.length, greaterThanOrEqualTo(190));
      } finally {
        engine.dispose();
      }
    },
    skip: !enabled,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    '40-line OCR memory with immediate output disposal',
    () {
      final engine = OcrEngine(
        detPath: '$modelDir/ppocrv6_det.onnx',
        recPath: '$modelDir/ppocrv6_rec.onnx',
        dict: File('$modelDir/ppocrv6_dict.txt').readAsLinesSync(),
      );
      final page = image.Image(width: 1080, height: 1600);
      image.fill(page, color: image.ColorRgb8(255, 255, 255));
      for (var row = 0; row < 39; row++) {
        image.drawString(
          page,
          'Hello world line $row',
          font: image.arial24,
          x: 40,
          y: 30 + row * 40,
          color: image.ColorRgb8(0, 0, 0),
        );
      }
      final bytes = image.encodePng(page);
      engine.prewarm();
      final before = ProcessInfo.currentRss;
      final watch = Stopwatch()..start();
      try {
        final result = engine.recognizeDocument(bytes);
        watch.stop();
        stdout.writeln(
          'MEMORY_MEASUREMENT lines=${result.lines.length} ms=${watch.elapsedMilliseconds} rssBefore=$before peakRss=${ProcessInfo.maxRss}',
        );
        expect(result.lines, isNotEmpty);
      } finally {
        engine.dispose();
      }
    },
    skip: !enabled,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
