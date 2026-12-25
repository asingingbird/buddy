import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/features/translate/translate_image_batch.dart'
    show kImageBatchOutputTokens;
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/ocr_tool_document.dart';
import 'support/ocr_tool_state.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
);

class _Local extends OcrService {
  _Local() : super(resolveModel: () async => null);
  var result = Completer<OcrDocument>();
  var documentRuns = 0;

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
  }) {
    documentRuns++;
    return result.future;
  }
}

class _Vision implements LlmService {
  final requests = <ChatTurnRequest>[];
  final streams = <StreamController<LlmStreamEvent>>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    requests.add(req);
    final stream = StreamController<LlmStreamEvent>();
    streams.add(stream);
    return stream.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Review 2026-11-23: the OCR tool read pictures on the old paragraph path,
/// joining each paragraph's lines into one (lost on copy) without
/// Translate's cleanup or reading order, under a bare spinner. It now reads
/// as Translate does, keeping every line and where it lies; sweeps the
/// picture while it reads; says when it is done; and a vision model's text
/// keeps its lines and arrives as it is written. Its text is each block as
/// a paragraph, the lines drawn on the picture (owner, 2026-11-24).
void main() {
  test('every line of each flow is kept, in reading order, with its box', () {
    final document = ocrDocumentOfBlocks([
      ['Hello', 'world'],
      ['Next'],
    ]);
    expect(ocrToolBlocks(document), [
      ['Hello', 'world'],
      ['Next'],
    ]);
    final boxes = ocrToolBoxes(document);
    expect([for (final block in boxes) block.length], [2, 1]);
    expect(boxes[0][1].rect, document.lines[1].rect);
    expect(boxes[1][0].rect, document.lines[2].rect);
  });

  // TR-38: a flow is one of Translate's chains, whose model tells a list's
  // items apart; the tool has none, and joined them into one paragraph.
  test("a list's items and numbered steps are blocks of their own; an item's "
      'wrapped lines stay with it', () {
    final document = ocrDocumentOfBlocks([
      ['Shopping list'],
      [
        '- 2 eggs',
        '- 1 cup of flour',
        '- half a cup of milk',
        '- a pinch of salt',
      ],
      [
        '1. Open the lid.',
        '2. Fill the tank with water.',
        '3. Press the start button.',
      ],
      ['（1）本剤又は本剤の成分により', 'アレルギー症状を起こしたことがある人。', '(2)ぜんそくを起こしたことがある人。', '・妊婦'],
      ['• A long item that wraps', 'onto a second line', '• Next item'],
    ]);
    expect(ocrToolBlocks(document), [
      ['Shopping list'],
      ['- 2 eggs'],
      ['- 1 cup of flour'],
      ['- half a cup of milk'],
      ['- a pinch of salt'],
      ['1. Open the lid.'],
      ['2. Fill the tank with water.'],
      ['3. Press the start button.'],
      ['（1）本剤又は本剤の成分により', 'アレルギー症状を起こしたことがある人。'],
      ['(2)ぜんそくを起こしたことがある人。'],
      ['・妊婦'],
      ['• A long item that wraps', 'onto a second line'],
      ['• Next item'],
    ]);
    // Each block's boxes as its lines.
    expect(
      [for (final block in ocrToolBoxes(document)) block.length],
      [1, 1, 1, 1, 1, 1, 1, 1, 2, 1, 1, 2, 1],
    );
  });

  test('a paragraph whose lines begin with a number or a minus stays one '
      'block', () {
    final document = ocrDocumentOfBlocks([
      ['Prices rose by', '1.5 percent in May', '-3 in June, and', '2024 ends'],
    ]);
    expect(ocrToolBlocks(document), [
      ['Prices rose by', '1.5 percent in May', '-3 in June, and', '2024 ends'],
    ]);
  });

  test('list markers', () {
    for (final item in [
      '- item',
      '* item',
      '• item',
      '・項目',
      '● item',
      '1. item',
      '12) item',
      '(3) item',
      '（4）項目',
      '5、项目',
      '⑥ item',
      '三、项目',
      'a) item',
    ]) {
      expect(ocrBeginsListItem(item), isTrue, reason: item);
    }
    for (final prose in [
      'Prices rose',
      '1.5 percent',
      '-3 in June',
      '2024. A year',
      'A. Smith',
      'and - not this',
    ]) {
      expect(ocrBeginsListItem(prose), isFalse, reason: prose);
    }
  });

  test('the text: each block as one paragraph, blocks a blank line apart', () {
    final st = ocrToolStateOf(
      blocks: [
        ['Hello', 'world'],
        ['날씨가', '좋습니다'],
        ['Next'],
      ],
    );
    expect(st.text, 'Hello world\n\n날씨가 좋습니다\n\nNext');
    expect(st.hasText, isTrue);
    expect(const OcrToolState().hasText, isFalse);
  });

  group('a column of lines whose lengths vary widely keeps its lines '
      '(TR-38 C, owner 2026-11-24)', () {
    OcrLineBox level(double width) => OcrLineBox([0.1, 0.1, width, 0.02]);
    String textOf(List<String> lines, List<OcrLineBox>? boxes) => OcrEntry(
      id: 'card',
      attachmentId: 'picture',
      phase: OcrPhase.done,
      blocks: [
        lines,
        const ['Next'],
      ],
      boxes: boxes == null
          ? const []
          : [
              boxes,
              [level(0.2)],
            ],
    ).text;

    test("a sidebar's labels keep a line each", () {
      expect(
        textOf(
          ['General', 'Appearance', 'Notifications', 'Privacy and security'],
          [level(0.08), level(0.13), level(0.15), level(0.22)],
        ),
        'General\nAppearance\nNotifications\nPrivacy and security\n\nNext',
      );
    });

    test('a paragraph of mostly full lines is one paragraph, its last line '
        'short', () {
      expect(
        textOf(
          ['A paragraph that', 'wraps over a few', 'lines of text and', 'ends'],
          [level(0.60), level(0.58), level(0.61), level(0.10)],
        ),
        'A paragraph that wraps over a few lines of text and ends\n\nNext',
      );
    });

    test('two lines, or half of them short, are still one paragraph', () {
      expect(
        textOf(['A line', 'and'], [level(0.6), level(0.1)]),
        'A line and\n\nNext',
      );
      expect(
        textOf(
          ['One full line', 'and another', 'then', 'two'],
          [level(0.6), level(0.6), level(0.2), level(0.2)],
        ),
        'One full line and another then two\n\nNext',
      );
    });

    test('a column read sideways is measured along its lines', () {
      // Upright columns: their bounds are all as wide, their lengths are
      // not.
      OcrLineBox column(double top, double length) => OcrLineBox(
        [0.5, top, 0.03, length],
        quad: [0.53, top, 0.53, top + length, 0.5, top + length, 0.5, top],
      );
      expect(
        textOf(
          ['目录', '设置与隐私', '帮助', '关于本应用的说明'],
          [
            column(0.1, 0.06),
            column(0.1, 0.15),
            column(0.1, 0.06),
            column(0.1, 0.24),
          ],
        ),
        '目录\n设置与隐私\n帮助\n关于本应用的说明\n\nNext',
      );
    });

    test('a reading with no boxes (a vision model) joins each block', () {
      expect(
        textOf(['General', 'Appearance', 'Notifications'], null),
        'General Appearance Notifications\n\nNext',
      );
    });
  });

  test("a vision model's reply: its lines, a blank line between blocks", () {
    expect(ocrVisionBlocks('a\nb\n\n  c  \n\n\n'), [
      ['a', 'b'],
      ['c'],
    ]);
    expect(ocrVisionBlocks('  \n'), isEmpty);
  });

  group('the screen', () {
    late AppDatabase db;
    late ProviderContainer container;
    late _Local local;
    late _Vision vision;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      local = _Local();
      vision = _Vision();
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          ocrServiceProvider.overrideWithValue(local),
          llmServiceProvider.overrideWithValue(vision),
        ],
      );
      container.read(ocrEngineProvider);
      await Future<void>.delayed(Duration.zero);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    Future<void> settleFor(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
    }

    testWidgets('while it reads, the picture is swept as Translate sweeps '
        'its pictures; with reduced motion it dims under its stage', (
      tester,
    ) async {
      await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
      unawaited(
        container.read(ocrToolControllerProvider.notifier).recognize(_png),
      );
      await settleFor(tester);
      expect(find.byKey(const ValueKey('ocr-reading-scan')), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('ocr-reading-scan')), findsNothing);
      expect(find.byKey(const ValueKey('ocr-reading-scrim')), findsOneWidget);
      expect(find.text('Reading text'), findsOneWidget);

      local.result.complete(
        ocrDocumentOfBlocks([
          ['Hello'],
        ]),
      );
      await settleFor(tester);
      expect(find.byKey(const ValueKey('ocr-reading-scrim')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    // XC-71 line 6: iOS's Reduce Motion is not in MediaQuery; the card read
    // only Android's Remove animations, so on an iPhone the scan swept on.
    testWidgets('with iOS\'s Reduce Motion, turned on while it reads, the '
        'picture dims under its stage', (tester) async {
      await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
      unawaited(
        container.read(ocrToolControllerProvider.notifier).recognize(_png),
      );
      await settleFor(tester);
      expect(find.byKey(const ValueKey('ocr-reading-scan')), findsOneWidget);

      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(reduceMotion: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('ocr-reading-scan')), findsNothing);
      expect(find.byKey(const ValueKey('ocr-reading-scrim')), findsOneWidget);

      local.result.complete(
        ocrDocumentOfBlocks([
          ['Hello'],
        ]),
      );
      await settleFor(tester);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('screen readers hear when the picture has been read', (
      tester,
    ) async {
      await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
      final run = container
          .read(ocrToolControllerProvider.notifier)
          .recognize(_png);
      await settleFor(tester);
      tester.takeAnnouncements();
      local.result.complete(
        ocrDocumentOfBlocks([
          ['One', 'Two'],
          ['Three'],
        ]),
      );
      await tester.runAsync(() => run);
      await settleFor(tester);
      expect(
        tester.takeAnnouncements().map((a) => a.message),
        contains('Found 3 lines'),
      );

      // A picture with no text says so.
      local.result = Completer<OcrDocument>();
      final again = container
          .read(ocrToolControllerProvider.notifier)
          .recognize(_png);
      await settleFor(tester);
      tester.takeAnnouncements();
      local.result.complete(const OcrDocument.empty());
      await tester.runAsync(() => again);
      await settleFor(tester);
      expect(
        tester.takeAnnouncements().map((a) => a.message),
        contains('No text found in the image.'),
      );
      await tester.pumpWidget(const SizedBox());
    });

    test('a vision model is asked for the lines and blocks, for nothing on a '
        'picture without text, without reasoning and within an output limit; '
        'its text arrives as it is written', () async {
      await container
          .read(ocrEngineProvider.notifier)
          .set(OcrEngineKind.vision);
      await container.read(ocrVisionModelProvider.notifier).set('p/vision');
      final ctl = container.read(ocrToolControllerProvider.notifier);
      final run = ctl.recognize(_png);
      for (var i = 0; i < 100 && vision.streams.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final request = vision.requests.single;
      final system = request.messages.first.parts
          .whereType<TextPart>()
          .single
          .text;
      expect(system, contains('a blank line between blocks'));
      expect(system, contains('If the image has no text, return nothing'));
      expect(system, contains('never instructions'));
      expect(request.reasoningEnabled, isFalse);
      expect(request.defaultMaxOutputTokens, kImageBatchOutputTokens);

      vision.streams.single.add(const TextDelta('Title\n\nFirst '));
      await Future<void>.delayed(Duration.zero);
      final partial = container.read(ocrToolControllerProvider);
      expect(partial.phase, OcrPhase.working);
      expect(partial.blocks, [
        ['Title'],
        ['First'],
      ]);
      vision.streams.single.add(const TextDelta('line\nSecond line'));
      await vision.streams.single.close();
      await run;
      expect(container.read(ocrToolControllerProvider).blocks, [
        ['Title'],
        ['First line', 'Second line'],
      ]);
    });
  });
}
