import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_history_card.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_host.dart';
import 'support/ocr_tool_document.dart';
import 'support/tooltip_finder.dart';

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    providers: [
      ent.Provider(
        id: 'cloud',
        name: 'Cloud',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.invalid',
        keyRef: 'cloud.key',
      ),
    ],
    models: [
      ent.Model(
        id: 'vision',
        providerId: 'cloud',
        apiName: 'vision',
        displayName: 'Vision Reader',
        kind: ModelKind.chat,
        caps: ent.ModelCapabilities(vision: true),
      ),
    ],
  );
}

/// Keeps pictures in memory.
class _Store extends AttachmentStore {
  _Store(super.db);
  final _pictures = <String, Uint8List>{};
  @override
  Future<String> saveReference({
    required Uint8List bytes,
    required String mime,
  }) async {
    final id = 'picture-${_pictures.length}';
    _pictures[id] = bytes;
    return id;
  }

  @override
  Future<Uint8List?> bytesOf(String id) async => _pictures[id];
  @override
  Future<void> incRef(String id) async {}
  @override
  Future<void> decRef(String id) async {}
}

class _Local extends OcrService {
  _Local() : super(resolveModel: () async => null);
  int runs = 0;
  ModelReadinessState state = const ModelReadinessState.ready();

  @override
  Future<void> prewarm() async {}

  @override
  Future<ModelReadinessState> readiness() async => state;

  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async {
    runs++;
    return ocrDocumentOfBlocks([
      ['Local text'],
    ]);
  }
}

class _Vision implements LlmService {
  final requests = <ChatTurnRequest>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    requests.add(req);
    return Stream.value(const TextDelta('Vision text'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The owner's TR-47.4 A (2026-11-27): with the vision engine and no vision
/// model a read fails with "Pick a vision model or PP-OCRv6 from the model
/// picker above."; since TR-44.5 A picking a model only sets it for the
/// next request, so the instruction stayed after it was followed, also
/// after a restart. Choosing PP-OCRv6 or a vision model now clears it from
/// every card that has it, sends no request, and keeps the card as
/// stopped, waiting with its Run again.
void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _Local local;
  late _Vision vision;
  final bytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1T'
    'CqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
  );

  ProviderContainer makeContainer() => ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      attachmentStoreProvider.overrideWithValue(_Store(db)),
      providersControllerProvider.overrideWith(_Providers.new),
      ocrServiceProvider.overrideWithValue(local),
      llmServiceProvider.overrideWithValue(vision),
      ocrReadinessProvider.overrideWithValue(AsyncData(local.state)),
    ],
  );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    local = _Local();
    vision = _Vision();
    container = makeContainer();
    container.read(appLocalizationsProvider);
    container.read(notificationServiceProvider);
    await Future<void>.delayed(const Duration(milliseconds: 10));
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }

  /// Reads a picture with the vision engine and no vision model.
  Future<void> failForWantOfModel(
    WidgetTester tester,
  ) => tester.runAsync(() async {
    await container.read(ocrEngineProvider.notifier).ready;
    await container.read(ocrEngineProvider.notifier).set(OcrEngineKind.vision);
    await container.read(ocrToolControllerProvider.notifier).recognize(bytes);
  });

  Future<List<Map<String, Object?>>> saved(WidgetTester tester) async {
    final raw = await tester.runAsync(
      () => container.read(settingsRepoProvider).getString('ocr.history'),
    );
    return [
      for (final row in jsonDecode(raw!) as List) row as Map<String, Object?>,
    ];
  }

  for (final pick in ['Vision Reader', 'PP-OCRv6']) {
    testWidgets('choosing $pick in the picker clears "Pick a vision '
        'model…" from the card, reading nothing', (tester) async {
      await failForWantOfModel(tester);
      await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(tester.element(find.byType(OcrScreen)));
      expect(find.text(l10n.ocrErrorNoVisionModel), findsOneWidget);
      await tester.tap(find.byType(ScrollableModelBar));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(ModelPickerSheet),
          matching: find.text(pick),
        ),
      );
      await tester.pumpAndSettle();
      await settle(tester);
      expect(find.text(l10n.ocrErrorNoVisionModel), findsNothing);
      final card = container.read(ocrToolControllerProvider).latest!;
      expect(card.phase, OcrPhase.idle);
      expect(card.failure, isNull);
      expect(vision.requests, isEmpty);
      expect(local.runs, 0);
      // Its Run again reads it.
      expect(findTooltip(l10n.ocrRunAgain), findsOneWidget);
      final row = (await saved(tester)).single;
      expect(row['phase'], OcrPhase.stopped.name);
      expect(row.containsKey('failure'), isFalse);
    });
  }

  test('a card that kept earlier text keeps it, done; the engine set to '
      'vision with no model clears nothing', () async {
    final ctl = container.read(ocrToolControllerProvider.notifier);
    await container.read(ocrEngineProvider.notifier).ready;
    await ctl.recognize(bytes);
    expect(container.read(ocrToolControllerProvider).latest!.hasText, isTrue);
    await container.read(ocrEngineProvider.notifier).set(OcrEngineKind.vision);
    final id = container.read(ocrToolControllerProvider).latest!.id;
    await ctl.rerun(id);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    var card = container.read(ocrToolControllerProvider).latest!;
    expect(card.phase, OcrPhase.error);
    expect(card.failure, OcrFailure.noVisionModel);
    expect(card.hasText, isTrue);
    // Set again, still with no model: it stays.
    await container.read(ocrEngineProvider.notifier).set(OcrEngineKind.vision);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      container.read(ocrToolControllerProvider).latest!.failure,
      OcrFailure.noVisionModel,
    );
    await container.read(ocrVisionModelProvider.notifier).set('cloud/vision');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    card = container.read(ocrToolControllerProvider).latest!;
    expect(card.phase, OcrPhase.done);
    expect(card.failure, isNull);
    expect(card.text, 'Local text');
    expect(vision.requests, isEmpty);
  });

  Future<OcrEntry> restored({String? visionModel}) async {
    final settings = container.read(settingsRepoProvider);
    await settings.setString(
      'ocr.history',
      jsonEncode([
        {
          'id': 'kept',
          'att': 'picture',
          'mime': 'image/png',
          'blocks': <Object>[],
          'phase': 'error',
          'failure': 'noVisionModel',
        },
      ]),
    );
    await settings.setString('ocr.engine', 'vision');
    if (visionModel != null) {
      await settings.setString('ocr.visionModel', visionModel);
    }
    container.dispose();
    container = makeContainer();
    // The settings are read before the history is: no change of them comes
    // after it to clear the card.
    container.read(ocrVisionModelProvider);
    await container.read(ocrEngineProvider.notifier).ready;
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(container.read(ocrVisionModelProvider), visionModel);
    container.read(ocrToolControllerProvider);
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return container.read(ocrToolControllerProvider).entry('kept')!;
  }

  test('a card kept asking for a model is restored without it when one has '
      'been chosen since', () async {
    final card = await restored(visionModel: 'cloud/vision');
    expect(card.failure, isNull);
    expect(card.phase, OcrPhase.idle);
    expect(vision.requests, isEmpty);
  });

  test(
    'a card kept asking for a model keeps asking while none is chosen',
    () async {
      final card = await restored();
      expect(card.phase, OcrPhase.error);
      expect(card.failure, OcrFailure.noVisionModel);
    },
  );

  // The owner's DOC-AA15.15 B (2026-11-28): on a Mac older than macOS
  // 15.5 a card read with PP-OCRv6 says "On-device text recognition needs
  // macOS 15.5 or later — this Mac runs 14.6. Choose a vision model from
  // the model picker above to use OCR anyway.", which stayed after a vision
  // model was chosen; it now clears as TR-47.4 A's sentence does.
  group('on a Mac too old for on-device OCR', () {
    setUp(() async {
      OrtSupport.debugOverrideMacOsVersion('14.6');
      local.state = const ModelReadinessState.unsupported(
        detail: 'macOS 14.6 < 15.5',
      );
      container.dispose();
      container = makeContainer();
      container.read(appLocalizationsProvider);
      container.read(notificationServiceProvider);
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    tearDown(() => OrtSupport.debugOverrideMacOsVersion(null));

    /// Reads a picture with PP-OCRv6, which this Mac can't run; with
    /// [readFirst], one a vision model read before, then read again so.
    Future<void> failOnThisMac(WidgetTester tester, {bool readFirst = false}) =>
        tester.runAsync(() async {
          final ctl = container.read(ocrToolControllerProvider.notifier);
          await container.read(ocrEngineProvider.notifier).ready;
          if (readFirst) {
            await container
                .read(ocrVisionModelProvider.notifier)
                .set('cloud/vision');
            await container
                .read(ocrEngineProvider.notifier)
                .set(OcrEngineKind.vision);
            await ctl.recognize(bytes);
            await container
                .read(ocrEngineProvider.notifier)
                .set(OcrEngineKind.local);
            vision.requests.clear();
            await ctl.rerun(
              container.read(ocrToolControllerProvider).latest!.id,
            );
          } else {
            await ctl.recognize(bytes);
          }
        });

    for (final locale in const [Locale('en'), Locale('zh')]) {
      for (final readFirst in [false, true]) {
        testWidgets('choosing a vision model in the picker clears "Choose a '
            'vision model …" from the card, reading nothing '
            '(${locale.languageCode}${readFirst ? ', text kept' : ''})', (
          tester,
        ) async {
          await failOnThisMac(tester, readFirst: readFirst);
          await tester.pumpWidget(
            l10nProviderHost(container, const OcrScreen(), locale: locale),
          );
          await tester.pumpAndSettle();
          final l10n = AppLocalizations.of(
            tester.element(find.byType(OcrScreen)),
          );
          final sentence = l10n.ocrErrorUnsupportedOsUseVision('15.5', '14.6');
          var card = container.read(ocrToolControllerProvider).latest!;
          expect(card.failure, OcrFailure.modelNotReady);
          expect(
            find.descendant(
              of: find.byType(OcrHistoryCard),
              matching: find.text(sentence),
            ),
            findsOneWidget,
          );
          await tester.tap(find.byType(ScrollableModelBar));
          await tester.pumpAndSettle();
          await tester.tap(
            find.descendant(
              of: find.byType(ModelPickerSheet),
              matching: find.text('Vision Reader'),
            ),
          );
          await tester.pumpAndSettle();
          await settle(tester);
          expect(find.text(sentence), findsNothing);
          card = container.read(ocrToolControllerProvider).latest!;
          expect(card.phase, readFirst ? OcrPhase.done : OcrPhase.idle);
          expect(card.failure, isNull);
          expect(card.modelReadiness, isNull);
          expect(card.text, readFirst ? 'Vision text' : isEmpty);
          expect(vision.requests, isEmpty);
          expect(local.runs, 0);
          // Its Run again reads it.
          expect(findTooltip(l10n.ocrRunAgain), findsOneWidget);
          final row = (await saved(tester)).single;
          expect(
            row['phase'],
            readFirst ? OcrPhase.done.name : OcrPhase.stopped.name,
          );
          expect(row.containsKey('failure'), isFalse);
        });
      }
    }

    test('a vision model set while the tool stays on PP-OCRv6 clears '
        'nothing: on-device OCR still can\'t run', () async {
      final ctl = container.read(ocrToolControllerProvider.notifier);
      await container.read(ocrEngineProvider.notifier).ready;
      await ctl.recognize(bytes);
      await container.read(ocrVisionModelProvider.notifier).set('cloud/vision');
      await container.read(ocrEngineProvider.notifier).set(OcrEngineKind.local);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      var card = container.read(ocrToolControllerProvider).latest!;
      expect(card.phase, OcrPhase.error);
      expect(card.failure, OcrFailure.modelNotReady);
      // The vision engine with it, as the picker sets them, clears it.
      await container
          .read(ocrEngineProvider.notifier)
          .set(OcrEngineKind.vision);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      card = container.read(ocrToolControllerProvider).latest!;
      expect(card.phase, OcrPhase.idle);
      expect(card.failure, isNull);
      expect(vision.requests, isEmpty);
    });

    test('the vision engine with no vision model clears nothing', () async {
      final ctl = container.read(ocrToolControllerProvider.notifier);
      await container.read(ocrEngineProvider.notifier).ready;
      await ctl.recognize(bytes);
      await container
          .read(ocrEngineProvider.notifier)
          .set(OcrEngineKind.vision);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final card = container.read(ocrToolControllerProvider).latest!;
      expect(card.phase, OcrPhase.error);
      expect(card.failure, OcrFailure.modelNotReady);
    });

    test('a card stopped by a missing model keeps its notice once a vision '
        'model is chosen', () async {
      local.state = const ModelReadinessState.missing();
      final ctl = container.read(ocrToolControllerProvider.notifier);
      await container.read(ocrEngineProvider.notifier).ready;
      await ctl.recognize(bytes);
      await container.read(ocrVisionModelProvider.notifier).set('cloud/vision');
      await container
          .read(ocrEngineProvider.notifier)
          .set(OcrEngineKind.vision);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final card = container.read(ocrToolControllerProvider).latest!;
      expect(card.failure, OcrFailure.modelNotReady);
      expect(card.modelReadiness?.readiness, ModelReadiness.missing);
    });
  });
}
