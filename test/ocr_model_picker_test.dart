import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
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
import 'package:buddy/ui/widgets/image_picker_buttons.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/ocr_tool_document.dart';
import 'support/ocr_tool_state.dart';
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
      ent.Model(
        id: 'text',
        providerId: 'cloud',
        apiName: 'text',
        displayName: 'Text Only',
        kind: ModelKind.chat,
      ),
      ent.Model(
        id: 'image',
        providerId: 'cloud',
        apiName: 'image',
        displayName: 'Image Generator',
        kind: ModelKind.chat,
        caps: ent.ModelCapabilities(vision: true, imageGen: true),
      ),
    ],
  );
}

class _Local extends OcrService {
  _Local() : super(resolveModel: () async => null);
  int runs = 0;

  @override
  Future<void> prewarm() async {}

  @override
  Future<ModelReadinessState> readiness() async =>
      const ModelReadinessState.ready();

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

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _Local local;
  late _Vision vision;

  ProviderContainer makeContainer() => ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      providersControllerProvider.overrideWith(_Providers.new),
      ocrServiceProvider.overrideWithValue(local),
      llmServiceProvider.overrideWithValue(vision),
      ocrReadinessProvider.overrideWithValue(
        const AsyncData(ModelReadinessState.missing()),
      ),
    ],
  );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    local = _Local();
    vision = _Vision();
    container = makeContainer();
    // Loaded now, as a card's delete offers Undo: a load left to the widget
    // test's clock would hold the database open past the test.
    container.read(appLocalizationsProvider);
    container.read(notificationServiceProvider);
    await Future<void>.delayed(const Duration(milliseconds: 10));
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Finder choice(String name) => find.descendant(
    of: find.byType(ModelPickerSheet),
    matching: find.text(name),
  );

  Future<void> waitForVision(WidgetTester tester, int requests) async {
    // pumpAndSettle drains frames, not the image-fitting isolate. Wait for
    // the real request and completed recognition, pumping both event loops.
    for (
      var attempt = 0;
      attempt < 500 &&
          (vision.requests.length < requests ||
              container.read(ocrToolControllerProvider).phase ==
                  OcrPhase.working);
      attempt++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(vision.requests, hasLength(requests));
    expect(container.read(ocrToolControllerProvider).phase, OcrPhase.done);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'one picker lists on-device first and only vision-input chat models',
    (tester) async {
      await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
      await tester.pumpAndSettle();
      expect(find.byType(SegmentedButton<OcrEngineKind>), findsNothing);
      expect(find.byType(ScrollableModelBar), findsOneWidget);
      await tester.tap(find.byType(ScrollableModelBar));
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byType(ModelPickerSheet)),
      );
      final pinned = choice('PP-OCRv6');
      final remote = choice('Vision Reader');
      expect(pinned, findsOneWidget);
      expect(remote, findsOneWidget);
      final pinnedRow = find.ancestor(
        of: pinned,
        matching: find.byType(ListTile),
      );
      expect(tester.widget<ListTile>(pinnedRow).selected, isTrue);
      expect(
        find.descendant(
          of: pinnedRow,
          matching: find.textContaining(l10n.settingsVoiceOnDevice),
        ),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(pinned).dy,
        lessThan(tester.getTopLeft(remote).dy),
      );
      expect(find.textContaining('Text Only'), findsNothing);
      expect(find.textContaining('Image Generator'), findsNothing);

      await tester.tap(remote);
      await tester.pumpAndSettle();
      expect(container.read(ocrEngineProvider), OcrEngineKind.vision);
      expect(container.read(ocrVisionModelProvider), 'cloud/vision');
      expect(find.text('Vision Reader'), findsOneWidget);
      expect(find.text(l10n.ocrActionDownloadModel), findsNothing);
      final choose = tester.widget<FilledButton>(
        find.descendant(
          of: find.byType(ChooseImageButton),
          matching: find.byType(FilledButton),
        ),
      );
      expect(choose.onPressed, isNotNull);
      await tester.runAsync(() async {
        final restored = makeContainer();
        restored.read(ocrVisionModelProvider);
        await restored.read(ocrEngineProvider.notifier).ready;
        await pumpEventQueue();
        expect(restored.read(ocrEngineProvider), OcrEngineKind.vision);
        expect(restored.read(ocrVisionModelProvider), 'cloud/vision');
        restored.dispose();
      });

      await tester.tap(find.byType(ScrollableModelBar));
      await tester.pumpAndSettle();
      await tester.tap(pinned);
      await tester.pumpAndSettle();
      expect(container.read(ocrEngineProvider), OcrEngineKind.local);
      expect(find.text(l10n.ocrActionDownloadModel), findsOneWidget);
      expect(
        await tester.runAsync(
          () => container.read(settingsRepoProvider).getString('ocr.engine'),
        ),
        'local',
      );
      expect(container.read(ocrVisionModelProvider), 'cloud/vision');
    },
  );

  // TR-44.5 A (owner, 2026-11-25: "change the model only affect the next
  // request"): choosing a model read the newest card again and kept
  // whatever it read, so a vision reading could become "No text found".
  testWidgets('a model chosen reads the next picture: no card is read again, '
      'and Run again reads a card with it', (tester) async {
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
    );
    await tester.runAsync(() async {
      await container.read(ocrEngineProvider.notifier).ready;
      await container.read(ocrToolControllerProvider.notifier).recognize(bytes);
    });
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await tester.pumpAndSettle();
    expect(local.runs, 1);
    Future<void> settleRuns() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
    }

    // A vision model chosen: nothing is sent, the card keeps its reading.
    await tester.tap(find.byType(ScrollableModelBar));
    await tester.pumpAndSettle();
    await tester.tap(choice('Vision Reader'));
    await tester.pumpAndSettle();
    await settleRuns();
    expect(container.read(ocrEngineProvider), OcrEngineKind.vision);
    expect(vision.requests, isEmpty);
    expect(local.runs, 1);
    expect(container.read(ocrToolControllerProvider).text, 'Local text');
    // The card's own Run again, in its bar above the picture, reads it
    // with the model chosen.
    await tester.ensureVisible(findTooltip('Run again'));
    await tester.pumpAndSettle();
    await tester.tap(findTooltip('Run again'));
    await tester.pump();
    await waitForVision(tester, 1);
    expect(vision.requests.single.modelRef, 'cloud/vision');
    expect(container.read(ocrToolControllerProvider).text, 'Vision text');
    // PP-OCRv6 chosen again: the vision reading stays, nothing is read.
    await tester.tap(find.byType(ScrollableModelBar));
    await tester.pumpAndSettle();
    await tester.tap(choice('PP-OCRv6'));
    await tester.pumpAndSettle();
    await settleRuns();
    expect(container.read(ocrEngineProvider), OcrEngineKind.local);
    expect(local.runs, 1);
    expect(vision.requests, hasLength(1));
    expect(container.read(ocrToolControllerProvider).text, 'Vision text');
    // Deleting the card leaves the picker, as Clear did before the tool
    // kept a history (owner, 2026-11-23).
    await tester.ensureVisible(findTooltip('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(findTooltip('Delete'));
    await tester.pumpAndSettle();
    expect(container.read(ocrToolControllerProvider).entries, isEmpty);
    expect(findTooltip('Run again'), findsNothing);
    expect(findTooltip('Delete'), findsNothing);
    // Unmounted with its Undo still open, as Translate's tests leave a
    // deleted card.
    await tester.pumpWidget(const SizedBox());
    await settleOcrHistory(tester);
  });

  // TR-39: the picker read the newest card again on any tap, the model
  // already chosen too; since TR-44.5 A no choice reads a card again.
  testWidgets('choosing the model already chosen reads nothing again', (
    tester,
  ) async {
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
    );
    await tester.runAsync(() async {
      await container.read(ocrEngineProvider.notifier).ready;
      await container.read(ocrToolControllerProvider.notifier).recognize(bytes);
    });
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await tester.pumpAndSettle();
    expect(local.runs, 1);
    await tester.tap(find.byType(ScrollableModelBar));
    await tester.pumpAndSettle();
    await tester.tap(choice('PP-OCRv6'));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(local.runs, 1);
    expect(container.read(ocrToolControllerProvider).text, 'Local text');
    await tester.pumpWidget(const SizedBox());
    await settleOcrHistory(tester);
  });
}
