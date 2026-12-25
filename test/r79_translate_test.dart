import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _Vision extends OcrEngineNotifier {
  @override
  OcrEngineKind build() {
    ready = Future<void>.value();
    return OcrEngineKind.vision;
  }
}

class _VisionModel extends OcrVisionModelNotifier {
  @override
  String? build() => 'p/m';
}

class _TranslateModel extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

class _Target extends TranslateTargetNotifier {
  @override
  TranslateLang? build() => TranslateLang.zh;
}

class _Llm implements LlmService {
  FinishReason reason = FinishReason.stop;
  final requests = <ChatTurnRequest>[];
  FutureOr<String> Function(String)? batch;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    yield TextDelta(
      batch == null ? 'Europe and As' : await batch!(req.messages.last.text),
    );
    yield StreamDone(reason);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

OcrDocument _document() {
  final lines = [
    for (var i = 0; i < 240; i++)
      OcrTextLine(
        id: 'g$i',
        text: 'Text $i',
        rect: [0.1, i * 0.05, 0.3, 0.04],
        readingOrder: i,
        estimatedLineHeight: 0.04,
        regionId: 'g$i',
      ),
  ];
  return OcrDocument(
    width: 100,
    height: 100,
    lines: lines,
    regions: [
      for (final line in lines)
        OcrLayoutRegion(
          id: line.id,
          kind: OcrRegionKind.text,
          rect: line.rect,
          lineIds: [line.id],
          readingOrder: line.readingOrder,
        ),
    ],
  );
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
  }) async => _document();
}

String _translations(String payload) => jsonEncode([
  for (final block in jsonDecode(payload) as List)
    for (final line in (block as Map)['lines'] as List)
      {
        'ids': [(line as List).first],
        't': 'Translated ${line.first}',
      },
]);

void main() {
  late AppDatabase db;
  late Directory root;
  late AttachmentStore attachments;
  late ProviderContainer container;
  late _Llm llm;
  late Uint8List small;

  Future<void> setup({Locale locale = const Locale('en')}) async {
    root = Directory.systemTemp.createTempSync('r79-translate');
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    attachments = AttachmentStore(db);
    llm = _Llm();
    small = Uint8List.fromList(img.encodePng(img.Image(width: 32, height: 32)));
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appLocalizationsProvider.overrideWithValue(
          lookupAppLocalizations(locale),
        ),
        attachmentStoreProvider.overrideWithValue(attachments),
        llmServiceProvider.overrideWithValue(llm),
        ocrServiceProvider.overrideWithValue(_Ocr()),
        ocrEngineProvider.overrideWith(_Vision.new),
        ocrVisionModelProvider.overrideWith(_VisionModel.new),
        translateModelRefProvider.overrideWith(_TranslateModel.new),
        translateTargetProvider.overrideWith(_Target.new),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
      root.deleteSync(recursive: true);
    });
  }

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(container, screen, locale: locale),
    );
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  for (final height in [8000, 9000, 12000]) {
    testWidgets(
      'TR-32.2: Vision preserves an 8000-side image, fits a 1200 × $height page to 8000',
      (tester) async {
        await tester.runAsync(() async {
          await setup();
          final bytes = Uint8List.fromList(
            img.encodePng(img.Image(width: 1200, height: height)),
          );
          await container
              .read(ocrToolControllerProvider.notifier)
              .recognize(bytes);
          final part =
              llm.requests.single.messages.last.parts.single as InlineImagePart;
          final sent = Uint8List.fromList(part.bytes);
          final decoded = img.decodeImage(sent)!;
          expect(decoded.height, lessThanOrEqualTo(8000));
          expect(decoded.width, closeTo(1200 * decoded.height / height, 1));
          expect(part.mime, 'image/png');
          if (height == 8000) expect(sent, bytes);
          expect(
            container.read(ocrToolControllerProvider).imageBytes,
            same(bytes),
          );
        });
      },
    );
  }

  testWidgets(
    'TR-32.2: a 6 MiB photo fits the 5 MiB base64 limit with real JPEG MIME',
    (tester) async {
      await tester.runAsync(() async {
        await setup();
        final jpeg = img.encodeJpg(
          img.Image(width: 100, height: 80),
          quality: 90,
        );
        final bytes = Uint8List(6 * 1024 * 1024)
          ..setRange(0, jpeg.length, jpeg);
        await container
            .read(ocrToolControllerProvider.notifier)
            .recognize(bytes, mime: 'image/jpeg');
        final part =
            llm.requests.single.messages.last.parts.single as InlineImagePart;
        expect(part.bytes.length, lessThanOrEqualTo(5 * 1024 * 1024 * 3 ~/ 4));
        expect(
          base64Encode(part.bytes).length,
          lessThanOrEqualTo(5 * 1024 * 1024),
        );
        expect(part.mime, 'image/jpeg');
        expect(img.decodeImage(Uint8List.fromList(part.bytes))!.width, 100);
        expect(
          container.read(ocrToolControllerProvider).imageBytes,
          same(bytes),
        );
      });
    },
  );

  for (final reason in [FinishReason.length, FinishReason.contentFilter]) {
    for (final locale in [const Locale('en'), const Locale('zh')]) {
      testWidgets(
        'TR-32.3: $reason Vision result names cut-off in ${locale.languageCode}, keeps text and clears on a new run',
        (tester) async {
          await tester.runAsync(() async {
            await setup();
            llm.reason = reason;
            await container
                .read(ocrToolControllerProvider.notifier)
                .recognize(small);
          });
          await pump(tester, const OcrScreen(), locale: locale);
          final l10n = AppLocalizations.of(
            tester.element(find.byType(OcrScreen)),
          );
          final warning = reason == FinishReason.length
              ? l10n.chatReplyLimit
              : l10n.chatReplySafety;
          expect(find.text(warning), findsOneWidget);
          final text = tester.widget<Text>(find.text(warning));
          expect(
            text.style!.color,
            Theme.of(tester.element(find.text(warning))).colorScheme.error,
          );
          expect(
            container.read(ocrToolControllerProvider).text,
            'Europe and As',
          );
          expect(findTooltip(l10n.ocrActionCopyAll), findsOneWidget);
          // The same picture read again: its card's Run again.
          await tester.runAsync(() async {
            llm.reason = FinishReason.stop;
            final ctl = container.read(ocrToolControllerProvider.notifier);
            await ctl.rerun(ctl.state.latest!.id);
          });
          await tester.pumpAndSettle();
          expect(find.text(warning), findsNothing);
          expect(
            container.read(ocrToolControllerProvider).text,
            'Europe and As',
          );
        },
      );
    }
  }

  for (final malformed in [false, true]) {
    for (final locale in [const Locale('en'), const Locale('zh')]) {
      testWidgets(
        'REG-277: six batches, second ${malformed ? 'garbled' : 'filtered'} in ${locale.languageCode}; history keeps only count',
        (tester) async {
          late ImageEntry entry;
          await tester.runAsync(() async {
            await setup(locale: locale);
            // The second batch fails each time it is sent: a garbled reply
            // is asked for once more (review 2026-11-23), a refusal is not.
            var batch = 0;
            Set<Object?>? second;
            Set<Object?> lineIds(String payload) => {
              for (final block in jsonDecode(payload) as List)
                for (final line in (block as Map)['lines'] as List)
                  (line as List).first,
            };
            llm.batch = (payload) {
              if (++batch == 2) second = lineIds(payload);
              if (second != null && second!.containsAll(lineIds(payload))) {
                if (malformed) return 'not JSON';
                throw const LlmError(LlmErrorKind.contentFiltered, 'refused');
              }
              return _translations(payload);
            };
            final ctl = container.read(translateControllerProvider.notifier);
            await pumpEventQueue(times: 30);
            final id = ctl.state.imageEntries.single.id;
            final file = await attachments.save(
              bytes: small,
              mime: 'image/png',
            );
            await ctl.setImage(id, file);
            entry = ctl.state.imageEntries.single;
            expect(llm.requests, hasLength(malformed ? 7 : 6));
            expect(entry.batchesFailed, 1);
            expect(entry.phase, TranslatePhase.done);
          });
          await pump(tester, const TranslateScreen(), locale: locale);
          final l10n = AppLocalizations.of(
            tester.element(find.byType(TranslateScreen)),
          );
          final warning = malformed
              ? l10n.translateErrorPartialBatches(1)
              : '${l10n.translateErrorPartialBatches(1)}\n${l10n.errorContentFiltered}';
          expect(find.text(warning), findsOneWidget);
          final restored = ImageEntry.fromJson(
            entry.toJson(),
          ).copyWith(phase: TranslatePhase.done);
          expect(restored.toJson().containsKey('batchCause'), isFalse);
          final ctl = container.read(translateControllerProvider.notifier);
          ctl.state = ctl.state.copyWith(imageEntries: [restored]);
          await tester.pumpAndSettle();
          expect(
            find.text(l10n.translateErrorPartialBatches(1)),
            findsOneWidget,
          );
          expect(
            find.text(
              '${l10n.translateErrorPartialBatches(1)}\n${l10n.errorContentFiltered}',
            ),
            findsNothing,
          );
        },
      );
    }
  }
}
