import 'dart:math' as math;

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/draw/image_viewer_page.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_line_overlay.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/translate/picture_text_sheet.dart';
import 'package:buddy/features/translate/translate_scan_layer.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/app_text_area.dart';
import 'package:buddy/ui/widgets/image_viewer_button.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderParagraph, SelectionStatus;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

final _en = AppLocalizationsEn();

Uint8List _png(int width, int height) => Uint8List.fromList(
  image.encodePng(image.Image(width: width, height: height)),
);

/// Two columns, each a block: reading order is the left column, then the
/// right, while on screen each right line sits beside a left one.
const _blocks = [
  ['Left one', 'left two'],
  ['Right one', 'right two'],
];
const _boxes = [
  [
    OcrLineBox([0.05, 0.10, 0.40, 0.08]),
    OcrLineBox([0.05, 0.22, 0.40, 0.08]),
  ],
  [
    OcrLineBox([0.55, 0.10, 0.40, 0.08]),
    OcrLineBox([0.55, 0.22, 0.40, 0.08]),
  ],
];

class _History extends OcrToolController {
  _History(this.entries);
  final List<OcrEntry> entries;

  @override
  OcrToolState build() => OcrToolState(entries: entries);

  void add(OcrEntry entry) =>
      state = OcrToolState(entries: [...state.entries, entry]);
}

/// Owner, 2026-11-24: a read picture shows each line's box, its text laid
/// over it to be selected and copied (across lines, part of a line, in
/// reading order); the text itself opens from the card's bar, each block as
/// a paragraph; no text pane beside the picture.
void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late List<String> copied;

  setUp(() {
    copied = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> pump(
    WidgetTester tester, {
    Uint8List? picture,
    List<List<String>> blocks = _blocks,
    List<List<OcrLineBox>> boxes = _boxes,
  }) async {
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrToolControllerProvider.overrideWith(
          () => _History([
            OcrEntry(
              id: 'card',
              imageBytes: picture ?? _png(1000, 500),
              blocks: blocks,
              boxes: boxes,
              phase: OcrPhase.done,
            ),
          ]),
        ),
        ocrServiceProvider.overrideWithValue(
          OcrService(resolveModel: () async => null),
        ),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  Finder line(String text) => find.descendant(
    of: find.byType(OcrLineOverlay),
    matching: find.text(text),
  );

  /// The point [fraction] of the way along [text]'s line, at its middle
  /// height: its glyphs are stretched evenly over the line's box.
  Offset along(WidgetTester tester, String text, double fraction) {
    final rect = tester.getRect(line(text));
    return Offset(rect.left + rect.width * fraction, rect.center.dy);
  }

  Future<void> drag(WidgetTester tester, Offset from, Offset to) async {
    final gesture = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(Offset.lerp(from, to, 0.5)!);
    await tester.pump();
    await gesture.moveTo(to);
    await tester.pump();
    await gesture.up();
    await tester.pump();
  }

  Future<void> copy(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  testWidgets('one box per line, over the line, drawn as Translate outlines '
      'the lines it found; no text pane', (tester) async {
    // A tall picture: contained in the card, narrower than it.
    await pump(tester, picture: _png(300, 600));
    final shown = tester.getRect(find.byType(Image).first);
    final drawn = Alignment.center.inscribe(
      applyBoxFit(BoxFit.contain, const Size(300, 600), shown.size).destination,
      shown,
    );
    expect(drawn.width, lessThan(shown.width - 100));
    final overlay = tester.getRect(find.byType(OcrLineOverlay));
    expect(overlay.left, moreOrLessEquals(drawn.left, epsilon: 0.5));
    expect(overlay.top, moreOrLessEquals(drawn.top, epsilon: 0.5));
    expect(overlay.width, moreOrLessEquals(drawn.width, epsilon: 0.5));
    expect(overlay.height, moreOrLessEquals(drawn.height, epsilon: 0.5));
    for (final (b, block) in _blocks.indexed) {
      for (final (i, text) in block.indexed) {
        final r = _boxes[b][i].rect;
        final rect = tester.getRect(line(text));
        expect(rect.left, moreOrLessEquals(drawn.left + r[0] * drawn.width));
        expect(rect.top, moreOrLessEquals(drawn.top + r[1] * drawn.height));
        expect(rect.width, moreOrLessEquals(r[2] * drawn.width));
        expect(rect.height, moreOrLessEquals(r[3] * drawn.height));
      }
    }
    // The outlines: one per line, where each line lies.
    final outlines = tester.widget<TranslateScanLayer>(
      find.byKey(const ValueKey('ocr-line-boxes')),
    );
    expect(outlines.found, [
      for (final block in _boxes)
        for (final box in block) box.rect,
    ]);
    expect(tester.getRect(find.byKey(const ValueKey('ocr-line-boxes'))), drawn);
    expect(find.byType(AppTextArea), findsNothing);
    expect(find.byKey(const ValueKey('ocr-reading')), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a drag across lines selects them in reading order, and Ctrl+C '
      'copies them, a block as its paragraph', (tester) async {
    await pump(tester);
    // From the start of the left column's first line to the end of the
    // right column's first line, beside it.
    await drag(
      tester,
      along(tester, 'Left one', 0.01),
      along(tester, 'Right one', 0.99),
    );
    await copy(tester);
    expect(copied, ['Left one left two\n\nRight one']);
    // The selection has the focus, not the picture: no focus ring on it.
    final ring = tester.widget<CustomPaint>(
      find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint && widget.foregroundPainter is PictureOutline,
      ),
    );
    expect((ring.foregroundPainter! as PictureOutline).color, isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a copy keeps the lines of a column of short labels, one a '
      'line (TR-38 C)', (tester) async {
    await pump(
      tester,
      blocks: const [
        ['General', 'Appearance', 'Notifications'],
        ['Right one', 'right two'],
      ],
      boxes: const [
        [
          OcrLineBox([0.05, 0.10, 0.10, 0.06]),
          OcrLineBox([0.05, 0.20, 0.12, 0.06]),
          OcrLineBox([0.05, 0.30, 0.30, 0.06]),
        ],
        [
          OcrLineBox([0.55, 0.10, 0.40, 0.08]),
          OcrLineBox([0.55, 0.22, 0.40, 0.08]),
        ],
      ],
    );
    await drag(
      tester,
      along(tester, 'General', 0.01),
      along(tester, 'Right one', 0.99),
    );
    await copy(tester);
    expect(copied, ['General\nAppearance\nNotifications\n\nRight one']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  group('where the recognizer placed the letters (owner, 2026-11-24)', () {
    // "Left " takes 70% of the line, "one" the rest: an even stretch would
    // put "one" at 5/8 of it.
    const placed = [0.0, 0.14, 0.28, 0.42, 0.56, 0.70, 0.80, 0.90, 1.0];
    List<List<OcrLineBox>> boxesWith(List<double>? edges) => [
      [OcrLineBox(_boxes[0][0].rect, edges: edges), _boxes[0][1]],
      _boxes[1],
    ];

    RenderParagraph paragraph(WidgetTester tester, String text) =>
        tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.byType(OcrLineOverlay),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is RichText && widget.text.toPlainText() == text,
            ),
          ),
        );

    /// Where [from] to [to] of [text] begins on screen.
    double startOf(WidgetTester tester, String text, int from, int to) {
      final line = paragraph(tester, text);
      final box = line
          .getBoxesForSelection(
            TextSelection(baseOffset: from, extentOffset: to),
          )
          .first;
      return line.localToGlobal(Offset(box.left, box.top)).dx;
    }

    testWidgets('a word begins where its letter was read, and a drag from '
        'there selects it', (tester) async {
      await pump(tester, boxes: boxesWith(placed));
      final shown = tester.getRect(find.byType(OcrLineOverlay));
      final r = _boxes[0][0].rect;
      final left = shown.left + r[0] * shown.width;
      final width = r[2] * shown.width;
      expect(
        startOf(tester, 'Left one', 5, 8),
        moreOrLessEquals(left + 0.7 * width, epsilon: 0.5),
      );
      expect(
        startOf(tester, 'Left one', 1, 2),
        moreOrLessEquals(left + 0.14 * width, epsilon: 0.5),
      );
      final y = tester.getCenter(line('Left one')).dy;
      await drag(
        tester,
        Offset(left + 0.7 * width + 2, y),
        Offset(left + width - 2, y),
      );
      await copy(tester);
      expect(copied, ['one']);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('the text begins and ends where its first and last letters '
        'were read', (tester) async {
      await pump(
        tester,
        boxes: boxesWith(const [0.2, 0.3, 0.4, 0.5, 0.6, 0.65, 0.7, 0.75, 0.8]),
      );
      final shown = tester.getRect(find.byType(OcrLineOverlay));
      final r = _boxes[0][0].rect;
      final left = shown.left + r[0] * shown.width;
      final width = r[2] * shown.width;
      expect(
        startOf(tester, 'Left one', 0, 1),
        moreOrLessEquals(left + 0.2 * width, epsilon: 0.5),
      );
      final last = paragraph(tester, 'Left one');
      final box = last
          .getBoxesForSelection(
            const TextSelection(baseOffset: 7, extentOffset: 8),
          )
          .first;
      expect(
        last.localToGlobal(Offset(box.right, box.top)).dx,
        moreOrLessEquals(left + 0.8 * width, epsilon: 0.5),
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('places that do not fit the text leave it stretched over its '
        'box', (tester) async {
      await pump(tester, boxes: boxesWith(const [0.0, 0.5, 1.0]));
      final shown = tester.getRect(find.byType(OcrLineOverlay));
      final r = _boxes[0][0].rect;
      final text = tester.getRect(line('Left one'));
      expect(
        text.left,
        moreOrLessEquals(shown.left + r[0] * shown.width, epsilon: 0.5),
      );
      expect(text.width, moreOrLessEquals(r[2] * shown.width, epsilon: 0.5));
      final left = shown.left + r[0] * shown.width;
      expect(
        startOf(tester, 'Left one', 5, 8),
        moreOrLessEquals(left + 5 / 8 * r[2] * shown.width, epsilon: 0.5),
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });

  testWidgets('a drag within a line selects part of it', (tester) async {
    await pump(tester);
    // "Right one": its last three of nine letters.
    await drag(
      tester,
      along(tester, 'Right one', 6.2 / 9),
      along(tester, 'Right one', 0.99),
    );
    await copy(tester);
    expect(copied, ['one']);
    // Back across a line: from inside "left two" up to inside "Left one".
    copied.clear();
    await drag(
      tester,
      along(tester, 'left two', 4.2 / 8),
      along(tester, 'Left one', 5.2 / 8),
    );
    await copy(tester);
    expect(copied, ['one left']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets("the right-click menu's Copy copies the selection", (
    tester,
  ) async {
    await pump(tester);
    await drag(
      tester,
      along(tester, 'left two', 0.01),
      along(tester, 'Right one', 0.99),
    );
    final gesture = await tester.startGesture(
      along(tester, 'left two', 0.5),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy').last);
    await tester.pumpAndSettle();
    expect(copied, ['left two\n\nRight one']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('on a phone a long press selects a word, and the toolbar '
      'copies it', (tester) async {
    await pump(tester);
    await tester.longPressAt(along(tester, 'right two', 0.2));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy').last);
    await tester.pumpAndSettle();
    expect(copied, ['right']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a tilted line lies along its slant, and is selected along it', (
    tester,
  ) async {
    // A line turned 20° clockwise about (0.5, 0.5) in a square picture.
    const angle = 20 * math.pi / 180;
    const half = Offset(0.3, 0.04);
    final c = math.cos(angle), s = math.sin(angle);
    Offset turn(Offset p) =>
        Offset(0.5 + p.dx * c - p.dy * s, 0.5 + p.dx * s + p.dy * c);
    final corners = [
      turn(-half),
      turn(Offset(half.dx, -half.dy)),
      turn(half),
      turn(Offset(-half.dx, half.dy)),
    ];
    final xs = [for (final p in corners) p.dx];
    final ys = [for (final p in corners) p.dy];
    final left = xs.reduce(math.min), top = ys.reduce(math.min);
    final box = OcrLineBox(
      [left, top, xs.reduce(math.max) - left, ys.reduce(math.max) - top],
      quad: [
        for (final p in corners) ...[p.dx, p.dy],
      ],
    );
    await pump(
      tester,
      picture: _png(600, 600),
      blocks: const [
        ['Tilted words'],
      ],
      boxes: [
        [box],
      ],
    );
    // Outlined along its slant too.
    expect(
      tester
          .widget<TranslateScanLayer>(
            find.byKey(const ValueKey('ocr-line-boxes')),
          )
          .foundQuads,
      [box.quad],
    );
    final drawn = tester.getRect(find.byType(OcrLineOverlay));
    Offset at(Offset p) =>
        drawn.topLeft + Offset(p.dx * drawn.width, p.dy * drawn.height);
    final text = line('Tilted words');
    expect(
      tester.getTopLeft(text),
      offsetMoreOrLessEquals(at(corners[0]), epsilon: 0.5),
    );
    expect(
      tester.getBottomRight(text),
      offsetMoreOrLessEquals(at(corners[2]), epsilon: 0.5),
    );
    // Along the slant: its second word.
    final start = Offset.lerp(at(corners[0]), at(corners[1]), 7.2 / 12)!;
    final end = Offset.lerp(at(corners[0]), at(corners[1]), 0.99)!;
    final across = (at(corners[3]) - at(corners[0])) / 2;
    await drag(tester, start + across, end + across);
    await copy(tester);
    expect(copied, ['words']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a tap on the picture opens its viewer; with text selected, a '
      'tap clears it instead', (tester) async {
    await pump(tester);
    await tester.tapAt(along(tester, 'left two', 0.5));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage, skipOffstage: false), findsOneWidget);
    Navigator.of(tester.element(find.byType(ImageViewerPage))).pop();
    await tester.pumpAndSettle();

    await drag(
      tester,
      along(tester, 'Left one', 0.01),
      along(tester, 'Left one', 0.99),
    );
    await tester.tapAt(along(tester, 'right two', 0.5));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    await copy(tester);
    expect(copied, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a picture added drops a selection on another picture', (
    tester,
  ) async {
    // As in the app: a selection clears as its area loses the focus.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pump(tester);
    OcrLineSelectionDelegate delegate() =>
        tester
                .widget<SelectionContainer>(
                  find.byWidgetPredicate(
                    (widget) =>
                        widget is SelectionContainer &&
                        widget.delegate is OcrLineSelectionDelegate,
                  ),
                )
                .delegate!
            as OcrLineSelectionDelegate;
    await drag(
      tester,
      along(tester, 'Left one', 0.01),
      along(tester, 'left two', 0.99),
    );
    expect(delegate().value.status, SelectionStatus.uncollapsed);
    (container.read(ocrToolControllerProvider.notifier) as _History).add(
      OcrEntry(id: 'new', imageBytes: _png(400, 100), phase: OcrPhase.working),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(delegate().value.status, isNot(SelectionStatus.uncollapsed));
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a double-click selects a word, and opens no viewer', (
    tester,
  ) async {
    await pump(tester);
    final at = along(tester, 'left two', 6.5 / 8);
    for (var i = 0; i < 2; i++) {
      final click = await tester.startGesture(
        at,
        kind: PointerDeviceKind.mouse,
      );
      await click.up();
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage, skipOffstage: false), findsNothing);
    await copy(tester);
    expect(copied, ['two']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('the bar opens the detected text, each block a paragraph, to '
      'read, select and copy', (tester) async {
    await pump(tester);
    expect(find.byType(AppTextArea), findsNothing);
    await tester.tap(findTooltip(_en.ocrDetectedText));
    await tester.pumpAndSettle();
    final sheet = find.byKey(const ValueKey('ocr-detected-text-sheet'));
    expect(sheet, findsOneWidget);
    // The picture text sheet Translate's pictures share (XC-71.14 A).
    expect(tester.widget(sheet), isA<PictureTextSheet>());
    expect(
      find.descendant(of: sheet, matching: find.text(_en.ocrDetectedText)),
      findsOneWidget,
    );
    final area = tester.widget<AppTextArea>(
      find.descendant(of: sheet, matching: find.byType(AppTextArea)),
    );
    expect(area.text, 'Left one left two\n\nRight one right two');
    await tester.tap(
      find.descendant(of: sheet, matching: findTooltip(_en.actionCopy)),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(copied, ['Left one left two\n\nRight one right two']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a reading with no boxes (a vision model, or a card kept '
      'before them) shows the picture alone, its text behind the button', (
    tester,
  ) async {
    await pump(tester, boxes: const []);
    expect(find.byType(OcrLineOverlay), findsNothing);
    expect(find.byKey(const ValueKey('ocr-line-boxes')), findsNothing);
    expect(find.byType(AppTextArea), findsNothing);
    expect(findTooltip(_en.ocrDetectedText), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  group('the history keeps where the lines lie', () {
    test('boxes and slants round-trip; boxes that do not place every line '
        'are dropped', () {
      const entry = OcrEntry(
        id: 'a',
        attachmentId: 'att',
        blocks: [
          ['One', 'Two'],
        ],
        boxes: [
          [
            OcrLineBox([0.1, 0.2, 0.3, 0.04]),
            OcrLineBox(
              [0.123456789, 0.3, 0.3, 0.05],
              quad: [0.1, 0.3, 0.4, 0.31, 0.4, 0.35, 0.1, 0.34],
            ),
          ],
        ],
        phase: OcrPhase.done,
      );
      final kept = OcrEntry.fromJson(entry.toJson())!;
      expect(kept.hasBoxes, isTrue);
      expect(kept.boxes[0][0].rect, [0.1, 0.2, 0.3, 0.04]);
      expect(kept.boxes[0][0].quad, isNull);
      expect(kept.boxes[0][1].rect, [0.1235, 0.3, 0.3, 0.05]);
      expect(kept.boxes[0][1].quad, [
        0.1,
        0.3,
        0.4,
        0.31,
        0.4,
        0.35,
        0.1,
        0.34,
      ]);

      final json = entry.toJson()
        ..['boxes'] = [
          [
            [0.1, 0.2, 0.3, 0.04],
          ],
        ];
      expect(OcrEntry.fromJson(json)!.boxes, isEmpty);
      final legacy = entry.toJson()..remove('boxes');
      final old = OcrEntry.fromJson(legacy)!;
      expect(old.hasBoxes, isFalse);
      expect(old.text, 'One Two');
    });

    test('Lines or Paragraphs is retired: never backed up', () {
      expect(SettingsRepo.retiredKeys, contains('ocr.textLayout'));
      expect(SettingsRepo.isBackedUp('ocr.textLayout'), isFalse);
    });
  });
}
