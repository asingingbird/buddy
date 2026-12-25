import 'dart:async';
import 'dart:io';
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
import 'package:buddy/services/image/openai_image_backend.dart';
import 'package:buddy/ui/theme.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' as widgets;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/semantics_stops.dart';
import 'support/tooltip_finder.dart';

class _Draw extends DrawController {
  String? instruction;
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    capabilities: ImageCapabilities(maxReferences: 4),
    attempts: [
      DrawAttempt(
        id: 'attempt',
        request: ImageRequest(modelRef: 'p/m', prompt: 'Source'),
        candidates: [
          DrawCandidate(fileId: 'picture', mime: 'image/png', index: 0),
        ],
      ),
    ],
  );
  @override
  Future<void> regenerate(
    DrawAttempt attempt, {
    String? extraInstruction,
  }) async {
    instruction = extraInstruction;
  }

  // Retry's check before its dialog (DRAW-RETRY-OWNMODEL B) reads the
  // models; this card can always be retried.
  @override
  Future<bool> retryRefused(DrawAttempt attempt) async => false;
}

class _Store extends AttachmentStore {
  _Store(super.db, {this.width = 40, this.height = 20});
  final int width;
  final int height;
  int reads = 0;
  @override
  Future<Uint8List?> bytesOf(String id) async {
    reads++;
    return Uint8List.fromList(
      img.encodePng(img.Image(width: width, height: height)),
    );
  }
}

void main() {
  test('DOC-V10 guides use existing names and matching Draw sections', () {
    final draw = File('website/content/en/tools/draw.md').readAsStringSync();
    final chat = File('website/content/en/tools/chat.md').readAsStringSync();
    final zh = File('website/content/zh/tools/draw.md').readAsStringSync();
    // The Annotate screen's Apply sentence, a layout note, left both guides
    // with the owner's DOC-Z34 A (2026-11-27).
    expect(draw, isNot(contains("The Annotate screen's filled **Apply**")));
    expect(chat, contains('Read, Share and Report'));
    expect(chat, isNot(contains('Read aloud, Share and Report')));
    expect(zh.indexOf('每张结果图片的保存'), lessThan(zh.indexOf('## 编辑图片')));
    expect(zh, isNot(contains('标注页的蓝色')));
    expect(zh.indexOf('蒙版的 × 名为**移除蒙版**。'), greaterThan(zh.indexOf('## 编辑图片')));
  });
  for (final shape in [(40, 20, 16, 8), (20, 40, 8, 16), (4, 4, 4, 4)]) {
    test(
      'DRAW-36 decoder preserves short-side bound and key reuse $shape',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final store = _Store(db, width: shape.$1, height: shape.$2);
        final provider = DrawAttachmentImage(store, 'picture', 8);
        expect(provider, DrawAttachmentImage(store, 'picture', 8));
        expect(provider, isNot(DrawAttachmentImage(store, 'picture', 9)));
        Future<ImageInfo> image(ImageProvider source) {
          final result = Completer<ImageInfo>();
          final stream = source.resolve(ImageConfiguration.empty);
          late ImageStreamListener listener;
          listener = ImageStreamListener(
            (info, synchronous) {
              stream.removeListener(listener);
              result.complete(info);
            },
            onError: (Object error, StackTrace? stack) =>
                result.completeError(error, stack),
          );
          stream.addListener(listener);
          return result.future;
        }

        final first = await image(provider);
        expect((first.image.width, first.image.height), (shape.$3, shape.$4));
        first.dispose();
        final second = await image(DrawAttachmentImage(store, 'picture', 8));
        expect((second.image.width, second.image.height), (shape.$3, shape.$4));
        second.dispose();
        expect(store.reads, 1);
        await provider.evict();
      },
    );
  }
  for (final base in [
    'https://generativelanguage.googleapis.com/v1beta/openai/',
    'https://gateway.ai.cloudflare.com/v1/acct/gw/openai',
    'https://models.github.ai/inference',
    'https://openrouter.ai/api/v1',
    'https://api.openai.com',
  ]) {
    test('DRAW-35 image routes preserve configured base $base', () async {
      final urls = <String>[];
      Dio client() => Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              urls.add(options.uri.toString());
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'data': [
                      {'b64_json': 'AQ=='},
                    ],
                  },
                ),
              );
            },
          ),
        );
      final creds = ProviderCredentials(baseUrl: base, apiKey: 'test');
      const req = ImageRequest(
        modelRef: 'p/gpt-image-1',
        prompt: 'test',
        endpoint: ImageEndpoint.images,
      );
      await OpenAiImageBackend(
        dio: client(),
      ).generate(req, creds, cancelToken: CancelToken()).toList();
      await OpenAiCompatibleImageBackend(
        dio: client(),
      ).generate(req, creds, cancelToken: CancelToken()).toList();
      final trimmed = base.replaceAll(RegExp(r'/+$'), '');
      final root = Uri.parse(trimmed).path.isEmpty ? '$trimmed/v1' : trimmed;
      expect(urls, ['$root/images/generations', '$root/images/generations']);
    });
  }

  testWidgets('DRAW-37.1 Retry submits its instruction on Enter', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Store(db)),
        drawControllerProvider.overrideWith(_Draw.new),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await tester.pumpWidget(l10nProviderHost(c, const DrawScreen()));
    await tester.pumpAndSettle();
    await tester.tap(findTooltip('Retry'));
    await tester.pumpAndSettle();
    final field = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(field, 'More blue');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(
      (c.read(drawControllerProvider.notifier) as _Draw).instruction,
      'More blue',
    );
  });

  for (final memory in [true, false]) {
    testWidgets(
      memory
          ? 'DRAW-36 rows retain attachment keys, not encoded image bytes'
          : 'DRAW-37.2 typing leaves rows alone',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            attachmentStoreProvider.overrideWithValue(_Store(db)),
            drawControllerProvider.overrideWith(_Draw.new),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await tester.pumpWidget(l10nProviderHost(c, const DrawScreen()));
        await tester.pumpAndSettle();
        if (memory) {
          final images = tester.widgetList<Image>(find.byType(Image));
          expect(
            images.any((image) => image.image is DrawAttachmentImage),
            isTrue,
          );
          expect(
            images.any(
              (image) =>
                  image.image is MemoryImage ||
                  image.image is ResizeImage &&
                      (image.image as ResizeImage).imageProvider is MemoryImage,
            ),
            isFalse,
          );
        } else {
          var cardBuilds = 0;
          final old = widgets.debugOnRebuildDirtyWidget;
          widgets.debugOnRebuildDirtyWidget = (element, builtOnce) {
            if (element.widget.runtimeType.toString() == '_AttemptCard' ||
                element.widget.runtimeType.toString() == '_CandidateThumb') {
              cardBuilds++;
            }
            old?.call(element, builtOnce);
          };
          addTearDown(() => widgets.debugOnRebuildDirtyWidget = old);
          c.read(drawControllerProvider.notifier).setPrompt('Typing');
          await tester.pump();
          expect(cardBuilds, 0);
        }
      },
    );
  }

  for (final mask in [false, true]) {
    testWidgets(
      'REG-291.5 annotation tools have one named selected button ($mask)',
      (tester) async {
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
          final stops = semanticsStops(
            tester,
          ).where((node) => spokenName(node) == name).toList();
          expect(stops, hasLength(1), reason: name);
          expect(
            stops.single.getSemanticsData().flagsCollection.isButton,
            isTrue,
          );
          final flags = stops.single.getSemanticsData().flagsCollection;
          expect(
            flags.isSelected,
            name == 'Brush' ? ui.Tristate.isTrue : ui.Tristate.isFalse,
          );
          expect(
            flags.isEnabled,
            mask && name != 'Brush' ? ui.Tristate.isFalse : ui.Tristate.isTrue,
          );
        }
        semantics.dispose();
      },
    );
  }
}
