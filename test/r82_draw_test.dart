import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/draw/annotation_editor.dart';
import 'package:buddy/features/draw/draw_attachment_image.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/services/image/openai_compatible_image_backend.dart';
import 'package:buddy/ui/theme.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/semantics_stops.dart';

/// Every picture is one small PNG; [reads] counts the file reads.
class _CountingStore extends AttachmentStore {
  _CountingStore(super.db);
  int reads = 0;
  final _png = Uint8List.fromList(
    img.encodePng(img.Image(width: 300, height: 300)),
  );
  @override
  Future<Uint8List?> bytesOf(String id) async {
    reads++;
    return _png;
  }
}

/// A session of twenty finished cards of two pictures each.
class _Session extends DrawController {
  @override
  DrawState build() => DrawState(
    draft: const DrawDraft(modelRef: 'p/m'),
    capabilities: const ImageCapabilities(maxReferences: 4),
    attempts: [
      for (var i = 0; i < 20; i++)
        DrawAttempt(
          id: 'a$i',
          request: ImageRequest(modelRef: 'p/m', prompt: 'Picture $i', n: 2),
          candidates: [
            DrawCandidate(fileId: 'f$i-0', mime: 'image/png', index: 0),
            DrawCandidate(fileId: 'f$i-1', mime: 'image/png', index: 1),
          ],
        ),
    ],
  );
}

void main() {
  for (final (name, supported) in [
    ('xai/grok-imagine-image', true),
    ('xai/grok-imagine-image-2.0', true),
    ('xai/grok-2-image-1212', true),
    ('openrouter/x-ai/grok-2-image', true),
    ('grok-imagine-image', true),
    ('openai/gpt-image-1', false),
    ('xai/grok-imagine-video', false),
    ('gemini/gemini-2.5-flash-image', false),
  ]) {
    test('DRAW-34 a gateway-named xAI model asks for bytes: $name', () async {
      final requests = <RequestOptions>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              requests.add(options);
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'data': [
                      {
                        'b64_json':
                            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==',
                      },
                    ],
                  },
                ),
              );
            },
          ),
        );
      await OpenAiCompatibleImageBackend(dio: dio)
          .generate(
            ImageRequest(
              modelRef: 'p/$name',
              prompt: 'picture',
              endpoint: ImageEndpoint.images,
            ),
            const ProviderCredentials(
              baseUrl: 'https://gateway.example/v1',
              apiKey: 'test',
            ),
            cancelToken: CancelToken(),
          )
          .toList();
      final body = jsonDecode(requests.single.data as String) as Map;
      expect(body['model'], name);
      expect(body['response_format'], supported ? 'b64_json' : null);
    });
  }

  for (final mask in [false, true]) {
    testWidgets('REG-303 line 18: each Markup tool is named once ($mask)', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          AnnotationEditor(
            imageBytes: Uint8List.fromList(
              img.encodePng(img.Image(width: 8, height: 8)),
            ),
            allowMask: mask,
          ),
          theme: AppTheme.light(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      if (mask) {
        await tester.tap(find.text('Mask'));
        await tester.pump();
      }
      for (final name in ['Brush', 'Circle', 'Arrow']) {
        final stops = semanticsStops(tester).where((node) {
          final data = node.getSemanticsData();
          return data.label == name || data.tooltip == name;
        }).toList();
        expect(stops, hasLength(1), reason: name);
        final data = stops.single.getSemanticsData();
        // iOS reads label and tooltip both: the name once, as the tooltip.
        expect(data.label, isEmpty, reason: name);
        expect(data.tooltip, name);
        expect(data.flagsCollection.isButton, isTrue);
        expect(
          data.flagsCollection.isSelected,
          name == 'Brush' ? ui.Tristate.isTrue : ui.Tristate.isFalse,
        );
      }
      semantics.dispose();
    });
  }

  testWidgets('REG-303 line 20: resizing a window re-reads and re-decodes no '
      'Draw thumbnail', (tester) async {
    tester.view.physicalSize = const Size(700, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final cache = PaintingBinding.instance.imageCache..clear();
    addTearDown(cache.clear);
    final db = AppDatabase(NativeDatabase.memory());
    final store = _CountingStore(db);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
        drawControllerProvider.overrideWith(_Session.new),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    Future<void> settle() => tester.runAsync(() async {
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await tester.pump();
      }
    });
    await tester.pumpWidget(l10nProviderHost(c, const DrawScreen()));
    await settle();
    final thumbs = find.byWidgetPredicate(
      (w) => w is Image && w.image is DrawAttachmentImage,
      skipOffstage: false,
    );
    final built = thumbs.evaluate().length;
    expect(built, greaterThan(0));
    final reads = store.reads;
    final entries = cache.currentSize + cache.pendingImageCount;
    final sizes = <double>{};
    for (var width = 696.0; width >= 600; width -= 4) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pump();
      sizes.add(tester.getSize(thumbs.first).width);
    }
    await settle();
    expect(sizes.length, greaterThan(10), reason: 'thumbnails follow: $sizes');
    expect(store.reads, reads, reason: '$built thumbnails built');
    expect(cache.currentSize + cache.pendingImageCount, entries);
    // Each still decodes at least its physical size.
    for (final image in tester.widgetList<Image>(thumbs)) {
      expect(
        (image.image as DrawAttachmentImage).pixels,
        greaterThanOrEqualTo(image.width!.round()),
      );
    }
  });
}
