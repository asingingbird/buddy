import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_image.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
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

import 'r82_photo_metadata_test.dart'
    show orientationTiff, orientationVariants, orientedWebp;
import 'support/l10n_host.dart';
import 'support/ocr_tool_state.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Ocr extends OcrService {
  _Ocr() : super(resolveModel: () async => null);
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
  }) async => const OcrDocument.empty();
}

class _Llm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

/// Holds [incRef] at [gate] once [gated], so a test can land the startup
/// restore inside it.
class _GatedStore extends AttachmentStore {
  _GatedStore(super.db);
  bool gated = false;
  final gate = Completer<void>();
  @override
  Future<void> incRef(String id) async {
    if (gated) await gate.future;
    return super.incRef(id);
  }
}

/// Every picture is [bytes], whatever its id.
class _ReadableStore extends AttachmentStore {
  _ReadableStore(super.db, this.bytes);
  final Uint8List bytes;
  @override
  Future<Uint8List?> bytesOf(String id) => SynchronousFuture(bytes);
  @override
  Future<ImageSize?> dimensionsOf(String id) =>
      SynchronousFuture(imageDimensions(bytes));
}

class _Done extends OcrToolController {
  _Done(this.bytes);
  final Uint8List bytes;
  @override
  OcrToolState build() => ocrToolStateOf(
    imageBytes: bytes,
    phase: OcrPhase.done,
    blocks: const [
      ['Hello'],
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('TR-32 line 5: a pick the startup restore lands inside keeps its card '
      'and its place in the saved history', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final dir = Directory.systemTemp.createTempSync('r82-translate');
    PathProviderPlatform.instance = _Paths(dir.path);
    addTearDown(() async {
      await db.close();
      dir.deleteSync(recursive: true);
    });
    final store = _GatedStore(db);
    ProviderContainer container() => ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
        ocrServiceProvider.overrideWithValue(_Ocr()),
        llmServiceProvider.overrideWithValue(_Llm()),
        translateModelRefProvider.overrideWith(_Model.new),
      ],
    );
    final bytes = Uint8List.fromList(
      img.encodePng(img.Image(width: 32, height: 32)),
    );
    final old = await store.save(bytes: bytes, mime: 'image/png');
    await store.incRef(old);
    final seed = container();
    await seed
        .read(settingsRepoProvider)
        .setString(
          'translate.imageHistory',
          jsonEncode([ImageEntry(id: 'old', attachmentId: old).toJson()]),
        );
    seed.dispose();
    final picked = await store.save(
      bytes: Uint8List.fromList(
        img.encodePng(img.Image(width: 40, height: 20)),
      ),
      mime: 'image/png',
    );
    store.gated = true;
    final c = container();
    addTearDown(c.dispose);
    final ctl = c.read(translateControllerProvider.notifier);
    // As addImages does: the card, then its picture, whose incRef the
    // restore lands inside.
    ctl.addImageEntry();
    final id = ctl.state.imageEntries.last.id;
    final pending = ctl.setImage(id, picked);
    for (
      var i = 0;
      i < 200 && !ctl.state.imageEntries.any((e) => e.id == 'old');
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(ctl.state.imageEntries.any((e) => e.id == 'old'), isTrue);
    store.gate.complete();
    await pending;
    await pumpEventQueue(times: 50);
    final attached = {
      for (final e in ctl.state.imageEntries)
        if (e.attachmentId != null) e.id: e.attachmentId,
    };
    expect(attached, {'old': old, id: picked});
    final saved =
        jsonDecode(
              (await c
                  .read(settingsRepoProvider)
                  .getString('translate.imageHistory'))!,
            )
            as List;
    expect(
      {for (final e in saved) (e as Map)['id']},
      {'old', id},
      reason: 'the new picture is listed, so the launch sweep keeps it',
    );
  });

  group('TR-35 line 1: a turned WebP is measured as it is shown', () {
    test('its size is turned, as a JPEG\'s is', () {
      final webp = orientedWebp(img.Image(width: 48, height: 64), 6);
      expect(img.decodeWebP(webp)!.width, 64, reason: 'stored turned');
      final size = imageDimensions(webp)!;
      expect([size.width, size.height], [48, 64]);
      expect(size.aspect, 0.75);
      final upright = imageDimensions(
        orientedWebp(img.Image(width: 48, height: 64), 1),
      )!;
      expect([upright.width, upright.height], [64, 48]);
      final mirrored = imageDimensions(
        orientedWebp(img.Image(width: 48, height: 64), 2),
      )!;
      expect([mirrored.width, mirrored.height], [64, 48]);
    });

    for (final v in orientationVariants) {
      test('an orientation stored as ${v.name} is measured as Flutter shows '
          'it', () {
        final size = imageDimensions(
          orientedWebp(
            img.Image(width: 48, height: 64),
            v.value,
            exif: orientationTiff(v.value, little: v.little, type: v.type),
          ),
        )!;
        expect([size.width, size.height], v.turned ? [48, 64] : [64, 48]);
      });
    }

    test('an EXIF chunk the VP8X flags do not announce turns nothing, as '
        'Flutter shows it', () {
      final size = imageDimensions(
        orientedWebp(img.Image(width: 48, height: 64), 6, flags: 0x00),
      )!;
      expect([size.width, size.height], [64, 48]);
    });
  });

  group('Clear on a translation', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());
    ProviderContainer container() => ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );

    test('REG-303 line 22 and TR-35 line 2: forgets Stopped and the token '
        'limit, also after a restart', () async {
      final c = container();
      final ctl = c.read(translateControllerProvider.notifier);
      await pumpEventQueue(times: 50);
      ctl.state = ctl.state.copyWith(
        entries: const [
          TranslationEntry(
            id: 'stopped',
            source: 'Hello, how are you?',
            translation: 'Hola, ¿cómo',
            order: 1,
            stopped: true,
          ),
          TranslationEntry(
            id: 'limit',
            source: 'A long chapter',
            translation: 'Un capítulo',
            order: 2,
            phase: TranslatePhase.error,
            finishReason: FinishReason.length,
          ),
          TranslationEntry(id: 'blank'),
        ],
      );
      ctl.clearTranslation('stopped');
      ctl.clearTranslation('limit');
      TranslationEntry entry(TranslateController ctl, String id) =>
          ctl.state.entries.singleWhere((e) => e.id == id);
      expect(entry(ctl, 'stopped').stopped, isFalse);
      expect(entry(ctl, 'stopped').translation, '');
      expect(entry(ctl, 'limit').finishReason, isNull);
      expect(entry(ctl, 'limit').source, 'A long chapter');
      await pumpEventQueue(times: 50);
      final saved =
          jsonDecode(
                (await c
                    .read(settingsRepoProvider)
                    .getString('translate.history'))!,
              )
              as List;
      expect(saved, hasLength(2));
      for (final row in saved.cast<Map<String, dynamic>>()) {
        expect(row.containsKey('stopped'), isFalse);
        expect(row.containsKey('finishReason'), isFalse);
      }
      c.dispose();
      final restarted = container();
      addTearDown(restarted.dispose);
      final after = restarted.read(translateControllerProvider.notifier);
      for (var i = 0; i < 100 && after.state.entries.length < 3; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(entry(after, 'limit').phase, TranslatePhase.idle);
      expect(entry(after, 'limit').finishReason, isNull);
      expect(entry(after, 'stopped').stopped, isFalse);
    });

    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('REG-303 line 22: no Stopped over a cleared pane $locale', (
        tester,
      ) async {
        final c = container();
        addTearDown(c.dispose);
        final ctl = c.read(translateControllerProvider.notifier);
        await tester.runAsync(() => pumpEventQueue(times: 50));
        ctl.state = ctl.state.copyWith(
          entries: const [
            TranslationEntry(
              id: 'stopped',
              source: 'Hello, how are you?',
              translation: 'Hola, ¿cómo',
              order: 1,
              stopped: true,
            ),
            TranslationEntry(id: 'blank'),
          ],
        );
        await tester.pumpWidget(
          l10nProviderHost(c, const TranslateScreen(), locale: locale),
        );
        await tester.pumpAndSettle();
        final l10n = AppLocalizations.of(
          tester.element(find.byType(TranslateScreen)),
        );
        expect(find.text(l10n.actionStopped), findsOneWidget);
        ctl.clearTranslation('stopped');
        await tester.pumpAndSettle();
        expect(find.text('Hola, ¿cómo'), findsNothing);
        expect(find.text(l10n.actionStopped), findsNothing);
        await tester.runAsync(() => pumpEventQueue(times: 50));
      });
    }
  });

  testWidgets('TR-35 line 3: twenty window widths decode each pane at most '
      'twice, and the last decode fits the last box', (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final bytes = Uint8List.fromList(
      img.encodePng(img.Image(width: 400, height: 300)),
    );
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_ReadableStore(db, bytes)),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    final ctl = c.read(translateControllerProvider.notifier);
    await tester.runAsync(() => pumpEventQueue(times: 50));
    ctl.state = ctl.state.copyWith(
      imageEntries: const [
        ImageEntry(
          id: 'img-1',
          attachmentId: 'r82-resize',
          order: 1,
          phase: TranslatePhase.done,
          batchesDone: 1,
          batchesTotal: 1,
        ),
        ImageEntry(id: 'img-blank'),
      ],
    );
    await tester.pumpWidget(l10nProviderHost(c, const TranslateScreen()));
    await tester.runAsync(() async {
      for (var i = 0; i < 30; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    final source = find.byKey(const ValueKey('translate.source.img-1'));
    // Drawn from its attachment (CHAT-52), decoded to fit its box.
    AttachmentImage picture() =>
        tester
                .widget<Image>(
                  find.descendant(of: source, matching: find.byType(Image)),
                )
                .image
            as AttachmentImage;
    Size? overlay() => tester
        .widget<TranslateImageOverlay>(find.byType(TranslateImageOverlay))
        .displaySize;
    final pictures = {(picture().width, picture().height)};
    final overlays = {overlay()};
    for (var width = 920.0; width <= 1300; width += 20) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pump();
      pictures.add((picture().width, picture().height));
      overlays.add(overlay());
    }
    await tester.pump(const Duration(milliseconds: 300));
    pictures.add((picture().width, picture().height));
    overlays.add(overlay());
    expect(pictures, hasLength(lessThanOrEqualTo(2)), reason: '$pictures');
    expect(overlays, hasLength(lessThanOrEqualTo(2)), reason: '$overlays');
    final box = tester.getSize(source);
    expect(picture().width, (box.width).round());
    expect(overlay()!.width, (box.width).round());
  });

  testWidgets(
    'REG-291 line 19: twenty window heights use one OCR preview key',
    (tester) async {
      tester.view.physicalSize = const Size(900, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final bytes = Uint8List.fromList(
        img.encodePng(img.Image(width: 32, height: 24)),
      );
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          ocrServiceProvider.overrideWithValue(_Ocr()),
          ocrToolControllerProvider.overrideWith(() => _Done(bytes)),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.ready()),
          ),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await tester.pumpWidget(l10nProviderHost(c, const OcrScreen()));
      await tester.pumpAndSettle();
      final keys = <Object>{};
      final boxes = <double>{};
      for (var height = 600.0; height >= 400; height -= 10) {
        tester.view.physicalSize = Size(900, height);
        await tester.pump();
        final image = find.byType(Image, skipOffstage: false).first;
        boxes.add(tester.getSize(image).height);
        final picture = tester.widget<Image>(image).image;
        keys.add(
          (await tester.runAsync(
            () => picture.obtainKey(ImageConfiguration.empty),
          ))!,
        );
      }
      // A card's picture follows the card's width, not the window's height
      // (owner, 2026-11-23: the OCR tool's history of cards): one box, one
      // decode.
      expect(boxes, hasLength(1), reason: '$boxes');
      expect(keys, hasLength(1));
    },
  );
}
