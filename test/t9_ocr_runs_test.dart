import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/ocr_tool_document.dart';
import 'support/tooltip_finder.dart';

// Vision now fits real image bytes before contacting the model. Lifecycle
// tests therefore use a decodable picture, not placeholder bytes.
final _visionImage = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
);

/// Keeps pictures in memory, so a read picture is saved as on a device: one
/// that can't be saved raises a warning (owner, 2026-11-30, TR-54.4 A).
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

class _Vision implements LlmService {
  final streams = <StreamController<LlmStreamEvent>>[];
  final tokens = <LlmCancelToken?>[];
  final _started = <int, Completer<StreamController<LlmStreamEvent>>>{};

  Future<StreamController<LlmStreamEvent>> streamAt(int index) =>
      (index < streams.length
              ? Future.value(streams[index])
              : _started
                    .putIfAbsent(
                      index,
                      Completer<StreamController<LlmStreamEvent>>.new,
                    )
                    .future)
          .timeout(const Duration(seconds: 10));

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    final stream = StreamController<LlmStreamEvent>();
    streams.add(stream);
    tokens.add(cancel);
    _started.remove(streams.length - 1)?.complete(stream);
    return stream.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Local extends OcrService {
  _Local() : super(resolveModel: () async => null);
  final readinessResult = Completer<ModelReadinessState>();
  final result = Completer<OcrDocument>();
  Future<void>? cancellation;

  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) {
    cancellation = cancel;
    return result.future;
  }

  @override
  Future<ModelReadinessState> readiness() => readinessResult.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderContainer container;
  late _Vision vision;
  late _Local local;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    vision = _Vision();
    local = _Local();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Store(db)),
        llmServiceProvider.overrideWithValue(vision),
        ocrServiceProvider.overrideWithValue(local),
      ],
    );
    container.read(ocrEngineProvider);
    container.read(ocrVisionModelProvider);
    // Loaded now: a card's error reads its words, and a load still running
    // when the database closes would fail the next test.
    container.read(appLocalizationsProvider);
    await Future<void>.delayed(Duration.zero);
    await container.read(ocrEngineProvider.notifier).set(OcrEngineKind.vision);
    await container.read(ocrVisionModelProvider.notifier).set('test/vision');
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> waitForWidgetStream(WidgetTester tester, int index) async {
    for (
      var attempt = 0;
      attempt < 500 && vision.streams.length <= index;
      attempt++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(vision.streams.length, greaterThan(index));
  }

  test('an older card\'s failure stays on that card', () async {
    // Each picture is a card of its own (owner, 2026-11-23): a new one no
    // longer stops the one before it, nor takes its result.
    final ctl = container.read(ocrToolControllerProvider.notifier);
    final first = ctl.recognize(_visionImage);
    await vision.streamAt(0);
    final second = ctl.recognize(_visionImage);
    await vision.streamAt(1);
    vision.streams[1].add(const TextDelta('new result'));
    await vision.streams[1].close();
    await second;

    vision.streams[0].add(
      const StreamError(LlmError(LlmErrorKind.unknown, 'old failure')),
    );
    await vision.streams[0].close();
    await first;

    final st = container.read(ocrToolControllerProvider);
    expect(st.entries, hasLength(2));
    expect(st.entries.first.phase, OcrPhase.error);
    expect(st.entries.first.hasText, isFalse);
    expect(st.phase, OcrPhase.done);
    expect(st.text, 'new result');
    expect(vision.tokens.first?.isCancelled, isFalse);
  });

  test('vision failure preserves its localized typed cause', () async {
    final ctl = container.read(ocrToolControllerProvider.notifier);
    final run = ctl.recognize(_visionImage);
    await vision.streamAt(0);
    vision.streams.single.add(
      const StreamError(LlmError(LlmErrorKind.authInvalid, 'raw key failure')),
    );
    await vision.streams.single.close();
    await run;
    // Kept as its cause, worded when shown (XC-69.5).
    final card = container.read(ocrToolControllerProvider).latest!;
    expect(card.failure, OcrFailure.read);
    expect(
      ocrErrorText(AppLocalizationsEn(), card),
      AppLocalizationsEn().errorAuth,
    );
  });

  testWidgets('OCR Stop keeps the card for Run again; Delete removes it', (
    tester,
  ) async {
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
    );
    final ctl = container.read(ocrToolControllerProvider.notifier);
    await tester.runAsync(() async {
      final failed = ctl.recognize(bytes);
      await vision.streamAt(0);
      vision.streams.single.add(
        const StreamError(
          LlmError(LlmErrorKind.network, 'raw transport details'),
        ),
      );
      await vision.streams.single.close();
      await failed;
    });
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await tester.pumpAndSettle();
    expect(find.text(AppLocalizationsEn().errorNetwork), findsOneWidget);
    // The card's bar, above its picture, scrolled into view.
    await tester.ensureVisible(findTooltip('Run again'));
    await tester.pumpAndSettle();
    await tester.tap(findTooltip('Run again'));
    await tester.pump();
    await waitForWidgetStream(tester, 1);
    expect(vision.streams, hasLength(2));
    expect(find.byType(CircleStopButton), findsOneWidget);
    await tester.tap(find.byType(CircleStopButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(vision.tokens.last?.isCancelled, isTrue);
    expect(container.read(ocrToolControllerProvider).imageBytes, same(bytes));
    expect(find.text('Stopped'), findsOneWidget);
    expect(findTooltip('Run again'), findsOneWidget);
    await tester.runAsync(() => vision.streams.last.close());
    await tester.ensureVisible(findTooltip('Run again'));
    await tester.pump();
    await tester.tap(findTooltip('Run again'));
    await tester.pump();
    await waitForWidgetStream(tester, 2);
    expect(vision.streams, hasLength(3));
    expect(container.read(ocrToolControllerProvider).imageBytes, same(bytes));
    expect(find.byType(CircleStopButton), findsOneWidget);
    await tester.ensureVisible(findTooltip('Delete'));
    await tester.pump();
    await tester.tap(findTooltip('Delete'));
    await tester.pump();
    expect(vision.tokens.last?.isCancelled, isTrue);
    expect(container.read(ocrToolControllerProvider).entries, isEmpty);
    vision.streams.last.add(const TextDelta('late result'));
    await tester.runAsync(() => vision.streams.last.close());
    await tester.pump();
    expect(container.read(ocrToolControllerProvider).entries, isEmpty);
    expect(find.text('Stopped'), findsNothing);
    expect(find.text('late result'), findsNothing);
    expect(find.text(AppLocalizationsEn().ocrErrorNoText), findsNothing);
    // Unmounted with its Undo still open, as Translate's tests leave a
    // deleted card.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  test('keeps cleared state when vision finishes after clear', () async {
    final ctl = container.read(ocrToolControllerProvider.notifier);
    final run = ctl.recognize(_visionImage);
    await vision.streamAt(0);
    ctl.delete(container.read(ocrToolControllerProvider).latest!.id);

    vision.streams.single.add(const TextDelta('stale result'));
    await vision.streams.single.close();
    await run;

    expect(container.read(ocrToolControllerProvider).phase, OcrPhase.idle);
    expect(container.read(ocrToolControllerProvider).blocks, isEmpty);
    expect(vision.tokens.single?.isCancelled, isTrue);
  });

  for (final clear in [false, true]) {
    test(
      'Vision ${clear ? 'Clear' : 'Stop'} during image fitting never contacts the model',
      () async {
        final ctl = container.read(ocrToolControllerProvider.notifier);
        final run = ctl.recognize(_visionImage);
        if (clear) {
          ctl.delete(container.read(ocrToolControllerProvider).latest!.id);
        } else {
          ctl.stop();
        }
        await run;
        expect(vision.streams, isEmpty);
        expect(
          container.read(ocrToolControllerProvider).phase,
          clear ? OcrPhase.idle : OcrPhase.stopped,
        );
        expect(container.read(ocrToolControllerProvider).blocks, isEmpty);
        expect(
          container.read(ocrToolControllerProvider).imageBytes,
          clear ? isNull : same(_visionImage),
        );
      },
    );
  }

  test('keeps cleared state when local readiness fails after clear', () async {
    await container.read(ocrEngineProvider.notifier).set(OcrEngineKind.local);
    final ctl = container.read(ocrToolControllerProvider.notifier);
    final run = ctl.recognize(Uint8List.fromList([1]));
    ctl.delete(container.read(ocrToolControllerProvider).latest!.id);

    local.readinessResult.complete(const ModelReadinessState.missing());
    await run;

    expect(container.read(ocrToolControllerProvider).phase, OcrPhase.idle);
    expect(container.read(ocrToolControllerProvider).error, isNull);
  });

  test(
    'local Stop signals native cancellation and rejects late paragraphs',
    () async {
      await container.read(ocrEngineProvider.notifier).set(OcrEngineKind.local);
      local.readinessResult.complete(const ModelReadinessState.ready());
      final ctl = container.read(ocrToolControllerProvider.notifier);
      final bytes = Uint8List.fromList([1]);
      final run = ctl.recognize(bytes);
      await pumpEventQueue();
      expect(local.cancellation, isNotNull);
      ctl.stop();
      await local.cancellation!.timeout(const Duration(seconds: 1));
      local.result.complete(
        ocrDocumentOfBlocks([
          ['late'],
        ]),
      );
      await run;
      expect(container.read(ocrToolControllerProvider).phase, OcrPhase.stopped);
      expect(container.read(ocrToolControllerProvider).imageBytes, same(bytes));
      expect(container.read(ocrToolControllerProvider).blocks, isEmpty);
    },
  );

  testWidgets('OCR vision continues when its screen is hidden or removed', (
    tester,
  ) async {
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
    );
    // Started (and finished below) in runAsync: once the stream hands over
    // its first event, a run started in the fake-async zone queues the rest on
    // that zone's microtasks, which runAsync never flushes.
    late Future<void> run;
    await tester.runAsync(() async {
      run = container.read(ocrToolControllerProvider.notifier).recognize(bytes);
      await vision.streamAt(0);
    });
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const TickerMode(enabled: true, child: OcrScreen()),
      ),
    );
    await tester.pump();
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const TickerMode(enabled: false, child: OcrScreen()),
      ),
    );
    await tester.pump();
    expect(vision.tokens.single!.isCancelled, isFalse);
    // An OCR page pushed over the Tools hub is removed when it is left.
    await tester.pumpWidget(
      l10nProviderHost(container, const SizedBox.shrink()),
    );
    await tester.pump();
    expect(vision.tokens.single!.isCancelled, isFalse);
    expect(container.read(ocrToolControllerProvider).phase, OcrPhase.working);
    await tester.runAsync(() async {
      vision.streams.single.add(const TextDelta('after leaving'));
      await vision.streams.single.close();
      await run;
    });
    expect(container.read(ocrToolControllerProvider).phase, OcrPhase.done);
    expect(container.read(ocrToolControllerProvider).text, 'after leaving');
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets(
      'REG-237.12: the no-text hint stays 16 px from both edges at 360 px '
      '(${locale.languageCode})',
      (tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final bytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
        );
        await tester.runAsync(() async {
          await container
              .read(ocrEngineProvider.notifier)
              .set(OcrEngineKind.local);
          local.readinessResult.complete(const ModelReadinessState.ready());
          local.result.complete(const OcrDocument.empty());
          await container
              .read(ocrToolControllerProvider.notifier)
              .recognize(bytes);
        });
        expect(container.read(ocrToolControllerProvider).phase, OcrPhase.done);
        await tester.pumpWidget(
          l10nProviderHost(container, const OcrScreen(), locale: locale),
        );
        await tester.pumpAndSettle();

        final hint = (await AppLocalizations.delegate.load(
          locale,
        )).ocrErrorNoText;
        final paragraph = tester.renderObject<RenderParagraph>(find.text(hint));
        // The words' boxes: a space ending a line may hang past the edge
        // without showing.
        final boxes = [
          for (final word in RegExp(r'\S+').allMatches(hint))
            ...paragraph.getBoxesForSelection(
              TextSelection(baseOffset: word.start, extentOffset: word.end),
            ),
        ];
        expect(boxes, isNotEmpty);
        final toScreen = paragraph.getTransformTo(null);
        for (final box in boxes) {
          final rect = MatrixUtils.transformRect(toScreen, box.toRect());
          expect(rect.left, greaterThanOrEqualTo(AppSpacing.md));
          expect(rect.right, lessThanOrEqualTo(360 - AppSpacing.md));
        }
      },
    );
  }
}
