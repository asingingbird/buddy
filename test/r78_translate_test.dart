import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as entities;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/image_picking.dart';
import 'package:buddy/ui/widgets/menu_back_entry.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/ocr_tool_state.dart';

/// Round 78 (the seventeenth review's fix round): Translate and OCR.

class _PathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _PathProvider(this.dir);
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

/// Answers each request through [respond], which sees the batch payload and
/// returns the reply text, throws to fail the request, or waits.
class _Llm implements LlmService {
  _Llm(this.respond);
  final FutureOr<String> Function(String payload) respond;
  final payloads = <String>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    final payload = req.messages.last.text;
    payloads.add(payload);
    yield TextDelta(await respond(payload));
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ModelRef extends TranslateModelRefNotifier {
  @override
  String? build() => 'p1/m1';
}

class _Target extends TranslateTargetNotifier {
  @override
  TranslateLang? build() => TranslateLang.zh;
}

/// The line ids a request sends, in order: each block lists its lines as
/// [id, text] (design §5.11).
List<String> _ids(String payload) => [
  for (final block in jsonDecode(payload) as List)
    for (final line in (block as Map)['lines'] as List)
      (line as List).first as String,
];

String _translated(String payload) => jsonEncode([
  for (final id in _ids(payload))
    {
      'ids': [id],
      't': 'T-$id',
    },
]);

OcrDocument _document(int count) {
  final lines = [
    for (var i = 0; i < count; i++)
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

void main() {
  group('controller', () {
    late AppDatabase db;
    late AttachmentStore attachments;
    late Directory root;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      root = Directory.systemTemp.createTempSync('r78-translate');
      PathProviderPlatform.instance = _PathProvider(root.path);
      db = AppDatabase(NativeDatabase.memory());
      attachments = AttachmentStore(db);
    });
    tearDown(() async {
      await db.close();
      root.deleteSync(recursive: true);
    });

    ProviderContainer containerFor(_Llm llm, {int groups = 2}) {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(attachments),
          ocrServiceProvider.overrideWithValue(_Ocr(_document(groups))),
          llmServiceProvider.overrideWithValue(llm),
          translateModelRefProvider.overrideWith(_ModelRef.new),
          translateTargetProvider.overrideWith(_Target.new),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    /// A fresh launch on the same database: the launch sweep, then Translate
    /// restoring its history.
    Future<(TranslateState, int)> relaunch() async {
      AttachmentStore.startNewRun();
      final swept = await attachments.recountReferences();
      final container = containerFor(_Llm((_) => '[]'));
      container.read(translateControllerProvider);
      await pumpEventQueue(times: 50);
      return (container.read(translateControllerProvider), swept);
    }

    /// Waits for every image card's run to finish: it reads the picture and
    /// the database for real, so a fixed number of event-loop turns is not
    /// always enough.
    Future<void> settled(ProviderContainer container) async {
      for (var i = 0; i < 300; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final entries = container
            .read(translateControllerProvider)
            .imageEntries;
        if (!entries.any((e) => e.phase == TranslatePhase.working)) return;
      }
    }

    final picked = PickedImage(
      bytes: Uint8List.fromList([1, 2, 3, 4]),
      mime: 'image/png',
    );

    group('TR-31: a card is saved once the user asks for its translation', () {
      test('a picked image whose translation fails is listed after a '
          'restart, and the launch sweep keeps its picture', () async {
        final container = containerFor(
          _Llm((_) => throw const LlmError(LlmErrorKind.network, 'offline')),
        );
        final controller = container.read(translateControllerProvider.notifier);
        await pumpEventQueue();
        await controller.addImages([picked]);
        await settled(container);
        final failed = container
            .read(translateControllerProvider)
            .imageEntries
            .firstWhere((entry) => entry.attachmentId != null);
        expect(failed.phase, TranslatePhase.error);
        container.dispose();

        final (state, swept) = await relaunch();
        expect(swept, 0);
        final restored = state.imageEntries.where(
          (entry) => entry.attachmentId == failed.attachmentId,
        );
        expect(restored, hasLength(1));
        expect(restored.single.phase, TranslatePhase.idle);
        expect(await attachments.bytesOf(failed.attachmentId!), isNotNull);
      });

      test('a picked image still translating when the app goes is listed '
          'after a restart', () async {
        final never = Completer<String>();
        final llm = _Llm((_) => never.future);
        final container = containerFor(llm);
        final controller = container.read(translateControllerProvider.notifier);
        await pumpEventQueue();
        await controller.addImages([picked]);
        // The run is parked on its model request.
        for (var i = 0; i < 300 && llm.payloads.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final working = container
            .read(translateControllerProvider)
            .imageEntries
            .firstWhere((entry) => entry.attachmentId != null);
        expect(working.phase, TranslatePhase.working);
        container.dispose();

        final (state, swept) = await relaunch();
        expect(swept, 0);
        expect(
          state.imageEntries.where(
            (entry) => entry.attachmentId == working.attachmentId,
          ),
          hasLength(1),
        );
      });

      test('typed text whose translation fails is there after a '
          'restart', () async {
        final container = containerFor(
          _Llm((_) => throw const LlmError(LlmErrorKind.network, 'offline')),
        );
        final controller = container.read(translateControllerProvider.notifier);
        await pumpEventQueue();
        final id = container.read(translateControllerProvider).entries.last.id;
        controller.setSourceText(id, 'Guten Morgen');
        await controller.translate(id);
        await pumpEventQueue();
        expect(
          container.read(translateControllerProvider).entries.first.phase,
          TranslatePhase.error,
        );
        container.dispose();

        final (state, _) = await relaunch();
        expect(state.entries.map((entry) => entry.source), [
          'Guten Morgen',
          '',
        ]);
      });

      test('a card listed before the startup restore has read history '
          'keeps its live state and the other cards', () async {
        final attachment = await attachments.save(
          bytes: picked.bytes,
          mime: picked.mime,
        );
        final container = containerFor(_Llm(_translated));
        final controller = container.read(translateControllerProvider.notifier)
          ..state = const TranslateState(
            imageEntries: [
              ImageEntry(id: 'img-a'),
              ImageEntry(id: 'img-b'),
            ],
          );
        // No await before the run: the restore is still reading history.
        await controller.setImage('img-a', attachment);
        await settled(container);
        final entries = container
            .read(translateControllerProvider)
            .imageEntries;
        expect(entries.map((entry) => entry.id), ['img-a', 'img-b']);
        expect(entries.first.phase, TranslatePhase.done);
        expect(entries.first.boxes, hasLength(2));
        String? saved;
        for (var i = 0; i < 300 && saved == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          saved = await container
              .read(settingsRepoProvider)
              .getString('translate.imageHistory');
        }
        expect(saved, contains('img-a'));
      });
    });

    group('REG-277: a batch refused for its own text fails only itself', () {
      // 240 groups make 6 batches of 40; the second is refused.
      Future<(ImageEntry, _Llm)> run(
        LlmError refusal, {
        bool cloud = false,
      }) async {
        final llm = _Llm((payload) {
          if (_ids(payload).first == 'g40') throw refusal;
          return _translated(payload);
        });
        final container = containerFor(llm, groups: 240);
        if (cloud) {
          await container
              .read(providerRepoProvider)
              .upsertProvider(
                const entities.Provider(
                  id: 'p1',
                  name: 'Cloud',
                  kind: ProviderKind.openai,
                  baseUrl: 'https://example.com',
                  keyRef: 'test',
                ),
              );
        }
        final controller = container.read(translateControllerProvider.notifier);
        await pumpEventQueue();
        controller.addImageEntry();
        final id = container
            .read(translateControllerProvider)
            .imageEntries
            .last
            .id;
        final attachment = await attachments.save(
          bytes: picked.bytes,
          mime: picked.mime,
        );
        await controller.setImage(id, attachment);
        return (
          container
              .read(translateControllerProvider)
              .imageEntries
              .firstWhere((entry) => entry.id == id),
          llm,
        );
      }

      for (final (name, refusal, cloud) in [
        (
          'content filtered, local',
          const LlmError(LlmErrorKind.contentFiltered, 'content_filter'),
          false,
        ),
        (
          'content filtered, cloud',
          const LlmError(LlmErrorKind.contentFiltered, 'content_filter'),
          true,
        ),
        (
          'context too long, local',
          const LlmError(
            LlmErrorKind.contextLengthExceeded,
            'exceed_context_size_error',
          ),
          false,
        ),
        (
          'unknown, local',
          const LlmError(LlmErrorKind.unknown, 'odd reply'),
          false,
        ),
        (
          'bad request, local',
          const LlmError(LlmErrorKind.badRequest, 'bad text', httpStatus: 400),
          false,
        ),
      ]) {
        test('$name: batches 1 and 3-6 still translate', () async {
          final (entry, llm) = await run(refusal, cloud: cloud);
          expect(llm.payloads, hasLength(6));
          expect(entry.phase, TranslatePhase.done);
          expect(entry.boxes, hasLength(200));
          expect(entry.batchesFailed, 1);
        });
      }

      for (final (name, shared) in [
        ('bad key', const LlmError(LlmErrorKind.authInvalid, 'bad key')),
        ('no key', const LlmError(LlmErrorKind.authMissing, 'no key')),
        ('quota', const LlmError(LlmErrorKind.quotaExceeded, 'quota')),
        (
          'model not found',
          const LlmError(LlmErrorKind.badRequest, 'model not found'),
        ),
        (
          'provider not found',
          const LlmError(LlmErrorKind.badRequest, 'provider not found'),
        ),
        (
          'invalid address',
          const LlmError(
            LlmErrorKind.badRequest,
            'bad url',
            providerCode: 'invalid_base_url',
          ),
        ),
        (
          'provider 404',
          const LlmError(
            LlmErrorKind.unknown,
            'The model does not exist',
            httpStatus: 404,
            providerCode: 'model_not_found',
          ),
        ),
        // A web page where the API should answer (LLM-58.2 A names it).
        (
          'web page',
          const LlmError(
            LlmErrorKind.badRequest,
            'web page',
            httpStatus: 200,
            providerCode: 'base_url_web_page',
          ),
        ),
        // The server's certificate, untrusted for every batch alike
        // (LLM-58.1 A names it).
        (
          'untrusted certificate',
          const LlmError(
            LlmErrorKind.unknown,
            'untrusted certificate',
            providerCode: 'untrusted_certificate',
          ),
        ),
      ]) {
        test('$name, shared by every batch, still stops the rest', () async {
          final (entry, llm) = await run(shared);
          expect(llm.payloads, hasLength(2));
          expect(entry.boxes, hasLength(40));
        });
      }
    });
  });

  testWidgets('TR-32 line 1: the OCR preview decodes the picture to its '
      'box, not at full size', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final bytes = await tester.runAsync(
      () async => Uint8List.fromList(
        img.encodePng(img.Image(width: 2400, height: 1800)),
      ),
    );
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrServiceProvider.overrideWithValue(_Ocr(const OcrDocument.empty())),
        ocrToolControllerProvider.overrideWith(() => _Recognized(bytes!)),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    final raw = find.byType(RawImage);
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (tester.widget<RawImage>(raw.first).image != null) break;
    }
    final decoded = tester.widget<RawImage>(raw.first).image!;
    final box = tester.getSize(raw.first);
    // The picture is drawn within its card's box at DPR 3, at most 480 pt
    // tall (owner, 2026-11-23: the OCR tool's cards, as Translate's).
    expect(decoded.width, lessThanOrEqualTo((box.width * 3).ceil()));
    expect(decoded.height, lessThanOrEqualTo((box.height * 3).ceil()));
    expect(decoded.height, lessThanOrEqualTo(480 * 3));
    expect(decoded.width, lessThan(2400));
  });

  group('REG-284 line 5: an open list adds no back arrow to a tab', () {
    testWidgets('Translate as a tab, Source list open', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          ocrServiceProvider.overrideWithValue(_Ocr(const OcrDocument.empty())),
          ocrReadinessProvider.overrideWith(
            (ref) => const AsyncData(ModelReadinessState.ready()),
          ),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      await tester.pumpAndSettle();
      final back = find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(BackButton),
      );
      expect(back, findsNothing);
      await tester.tap(find.byType(MenuPickerField<TranslateLang?>).first);
      await tester.pumpAndSettle();
      // The closed Source pill already reads Auto-detect (the default), so
      // the open list is seen by its row: the pill's text and the row's.
      expect(find.text('Auto-detect'), findsNWidgets(2), reason: 'list open');
      expect(back, findsNothing);
      // Back still closes the list first.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Auto-detect'), findsOneWidget);
    });

    testWidgets('a menu on the first page (MenuBackEntry)', (tester) async {
      final entry = MenuBackEntry();
      var closed = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              appBar: AppBar(),
              body: TextButton(
                onPressed: () => entry.opened(context, () => closed++),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.byType(BackButton), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(closed, 1);
    });
  });
}

class _Recognized extends OcrToolController {
  _Recognized(this.bytes);
  final Uint8List bytes;
  @override
  OcrToolState build() => ocrToolStateOf(
    imageBytes: bytes,
    phase: OcrPhase.done,
    blocks: const [
      ['Text'],
    ],
  );
}
