// TR-41 line 10: Translate's scan outlined each line OCR found by its
// upright bounds, so a page photographed off level showed outlines several
// times taller than their lines, overlapping into a grid; the OCR tool,
// which shares the layer, outlines them along their slant.
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_card.dart';
import 'package:buddy/features/translate/translate_scan_layer.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

class _Ocr extends OcrService {
  _Ocr(this.document) : super(resolveModel: () async => null);
  final OcrDocument document;
  @override
  Future<ModelReadinessState> readiness() async =>
      const ModelReadinessState.ready();
  @override
  Future<void> prewarm() async {}
  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async => document;
}

class _Llm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    final ids = [
      for (final block in jsonDecode(req.messages.last.text) as List)
        for (final line in (block as Map)['lines'] as List)
          (line as List).first as String,
    ];
    yield TextDelta(
      jsonEncode([
        for (final id in ids)
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]),
    );
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p1/m1';
}

class _Target extends TranslateTargetNotifier {
  @override
  TranslateLang? build() => TranslateLang.zh;
}

class _Store extends AttachmentStore {
  _Store(super.db);
  final bytes = Uint8List.fromList(
    img.encodePng(img.Image(width: 80, height: 40)),
  );
  @override
  Future<Uint8List?> bytesOf(String id) async => bytes;
  @override
  Future<ImageSize?> dimensionsOf(String id) async => const ImageSize(80, 40);
}

/// A line turned about 6 degrees: its corners, and its upright bounds.
const _tiltedQuad = [0.1, 0.3, 0.6, 0.35, 0.6, 0.39, 0.1, 0.34];
const _tiltedBounds = [0.1, 0.3, 0.5, 0.09];

void main() {
  test('once OCR ends, a working picture lists each line found with its '
      'corners, and the finished one none', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final root = Directory.systemTemp.createTempSync('translate-tilt');
    PathProviderPlatform.instance = _Paths(root.path);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async {
      await db.close();
      root.deleteSync(recursive: true);
    });
    final attachments = AttachmentStore(db);
    final attachmentId = await attachments.save(
      bytes: Uint8List.fromList([1, 2, 3, 4]),
      mime: 'image/png',
    );
    const level = OcrTextLine(
      id: 'level',
      text: 'A level line',
      rect: [0.1, 0.1, 0.5, 0.04],
      readingOrder: 0,
      estimatedLineHeight: 0.04,
      regionId: 'level',
    );
    const tilted = OcrTextLine(
      id: 'tilted',
      text: 'A tilted line',
      rect: _tiltedBounds,
      readingOrder: 1,
      estimatedLineHeight: 0.04,
      regionId: 'tilted',
      angle: 6,
      quad: _tiltedQuad,
    );
    final document = OcrDocument(
      width: 100,
      height: 100,
      lines: const [level, tilted],
      regions: [
        for (final (i, line) in const [level, tilted].indexed)
          OcrLayoutRegion(
            id: line.id,
            kind: OcrRegionKind.text,
            rect: line.rect,
            lineIds: [line.id],
            readingOrder: i,
          ),
      ],
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(attachments),
        ocrServiceProvider.overrideWithValue(_Ocr(document)),
        llmServiceProvider.overrideWithValue(_Llm()),
        translateModelRefProvider.overrideWith(_Model.new),
        translateTargetProvider.overrideWith(_Target.new),
      ],
    );
    addTearDown(container.dispose);
    final scanned = <ImageEntry>[];
    container.listen(translateControllerProvider, (_, next) {
      final entry = next.imageEntries.firstWhere((e) => e.id == 'img-initial');
      if (entry.phase == TranslatePhase.working && entry.found.isNotEmpty) {
        scanned.add(entry);
      }
    });

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    expect(scanned, isNotEmpty);
    final first = scanned.first;
    expect(first.found, [level.rect, tilted.rect]);
    expect(first.foundQuads, [null, _tiltedQuad]);
    final done = container
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == 'img-initial');
    expect(done.phase, TranslatePhase.done);
    expect(done.found, isEmpty);
    expect(done.foundQuads, isEmpty);
  });

  testWidgets('a working card gives the scan each line\'s corners', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Store(db)),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const Scaffold(
          body: SingleChildScrollView(
            child: TranslateImageCard(
              reorderIndex: 0,
              canReorder: false,
              entry: ImageEntry(
                id: 'working',
                attachmentId: 'image',
                phase: TranslatePhase.working,
                found: [_tiltedBounds],
                foundQuads: [_tiltedQuad],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      for (
        var attempt = 0;
        attempt < 100 && find.byType(TranslateScanLayer).evaluate().isEmpty;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    final scan = tester.widget<TranslateScanLayer>(
      find.byType(TranslateScanLayer),
    );
    expect(scan.found, [_tiltedBounds]);
    expect(scan.foundQuads, [_tiltedQuad]);
    await tester.pumpWidget(const SizedBox());
  });
}
