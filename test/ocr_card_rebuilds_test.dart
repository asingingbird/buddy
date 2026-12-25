import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_history_card.dart';
import 'package:buddy/features/ocr/ocr_line_overlay.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/l10n_host.dart';
import 'support/ocr_tool_document.dart';

/// TR-49 line 2: each word a vision model streamed into an OCR card built
/// every card in the list again, each with its line overlay, since the
/// tool became a list of cards whose read shows the text as it arrives
/// (f9448e2e, 87cdafbb). Only the card that changes is built now, as in
/// Translate's list (TR-47 line 9); what the cards show is as before.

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
  Future<ImageSize?> dimensionsOf(String id) async => const ImageSize(16, 16);
  @override
  Future<void> incRef(String id) async {}
  @override
  Future<void> decRef(String id) async {}
}

/// On-device OCR that finds four blocks of four lines, or none when
/// [finds] is false.
class _Local extends OcrService {
  _Local() : super(resolveModel: () async => null);
  var finds = true;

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
  }) async => ocrDocumentOfBlocks([
    if (finds)
      for (var b = 0; b < 4; b++)
        [for (var l = 0; l < 4; l++) 'Block $b line $l of the page'],
  ]);
}

/// A vision model whose words the test sends one at a time.
class _Vision implements LlmService {
  final feed = StreamController<LlmStreamEvent>();
  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) =>
      feed.stream;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1T'
  'CqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
);

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _Local local;
  late _Vision vision;

  /// The OCR tool with [cards] pictures read on the device, then set to
  /// read with the vision model when [withVision].
  Future<OcrToolController> open(
    WidgetTester tester,
    int cards, {
    bool withVision = false,
  }) async {
    tester.view.physicalSize = const Size(1280, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    db = AppDatabase(NativeDatabase.memory());
    local = _Local();
    vision = _Vision();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Store(db)),
        providersControllerProvider.overrideWith(_Providers.new),
        ocrServiceProvider.overrideWithValue(local),
        llmServiceProvider.overrideWithValue(vision),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
      ],
    );
    container.read(appLocalizationsProvider);
    container.read(notificationServiceProvider);
    final ctl = container.read(ocrToolControllerProvider.notifier);
    await tester.runAsync(() async {
      await container.read(ocrEngineProvider.notifier).ready;
      for (var i = 0; i < cards; i++) {
        await ctl.recognize(_png);
      }
      if (withVision) {
        await container
            .read(ocrVisionModelProvider.notifier)
            .set('cloud/vision');
        await container
            .read(ocrEngineProvider.notifier)
            .set(OcrEngineKind.vision);
      }
    });
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await tester.pumpAndSettle();
    return ctl;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.runAsync(db.close);
  }

  /// The cards and line overlays built while [act] runs, by kind.
  Future<Map<String, int>> builds(Future<void> Function() act) async {
    final counts = <String, int>{};
    final old = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      final key = switch (element.widget) {
        OcrHistoryCard(:final entry) => 'card ${entry.phase.name}',
        OcrLineOverlay() => 'overlay',
        _ => null,
      };
      if (key != null) counts[key] = (counts[key] ?? 0) + 1;
      old?.call(element, builtOnce);
    };
    try {
      await act();
    } finally {
      debugOnRebuildDirtyWidget = old;
    }
    return counts;
  }

  testWidgets('a word a vision model streams into a card builds that card '
      'alone, not the cards read before it or their line overlays', (
    tester,
  ) async {
    final ctl = await open(tester, 3, withVision: true);
    expect(find.byType(OcrHistoryCard), findsNWidgets(3));
    expect(find.byType(OcrLineOverlay), findsNWidgets(3));
    late Future<void> read;
    await tester.runAsync(() async {
      read = ctl.recognize(_png);
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump();
    expect(find.byType(OcrHistoryCard), findsNWidgets(4));

    final counts = await builds(() async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() async {
          vision.feed.add(TextDelta(i == 0 ? 'word' : ' word$i'));
          await Future<void>.delayed(const Duration(milliseconds: 5));
        });
        await tester.pump();
      }
    });
    // The card read is built for each word; the three before it, 60 times
    // with their overlays at the pin, not at all.
    expect(counts['card working'], greaterThanOrEqualTo(20));
    expect(counts['card done'], isNull);
    expect(counts['overlay'], isNull);
    expect(
      container.read(ocrToolControllerProvider).latest!.text,
      contains('word19'),
    );

    await tester.runAsync(() async {
      vision.feed.add(const StreamDone(FinishReason.stop));
      await vision.feed.close();
      await read;
    });
    await tester.pumpAndSettle();
    // The card read shows what the model wrote; the others as before.
    expect(find.byType(OcrHistoryCard), findsNWidgets(4));
    expect(find.byType(OcrLineOverlay), findsNWidgets(3));
    await close(tester);
  });

  testWidgets('a card with no text still offers the vision model as it is '
      'set and stops offering it as Vision is chosen', (tester) async {
    final l10n = AppLocalizationsEn();
    final offer = find.text(l10n.ocrTryWithModel('Vision Reader'));
    await open(tester, 1);
    expect(find.byType(OcrLineOverlay), findsOneWidget);
    local.finds = false;
    final ctl = container.read(ocrToolControllerProvider.notifier);
    late Future<void> read;
    await tester.runAsync(() async {
      read = ctl.recognize(_png);
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    for (var i = 0; i < 5; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.runAsync(() => read);
    await tester.pumpAndSettle();
    expect(find.text(l10n.ocrErrorNoText), findsOneWidget);
    expect(offer, findsNothing);

    // The card's entry is the same; what it offers changes.
    // Chosen while the tool is open: the choice takes at once and is
    // saved as the frames go by.
    final set = await builds(() async {
      unawaited(
        container.read(ocrVisionModelProvider.notifier).set('cloud/vision'),
      );
      await tester.pumpAndSettle();
    });
    // Both cards are built again: the vision model is one of their inputs.
    expect(offer, findsOneWidget);
    expect(set['card done'], greaterThanOrEqualTo(2));

    unawaited(
      container.read(ocrEngineProvider.notifier).set(OcrEngineKind.vision),
    );
    await tester.pumpAndSettle();
    expect(offer, findsNothing);
    await close(tester);
  });
}
