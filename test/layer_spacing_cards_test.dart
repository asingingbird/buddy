import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/translate/translate_card_bars.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show RenderViewport;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'support/layer_spacing_app.dart'
    show
        LayerWindow,
        closeLayerApp,
        layerWindows,
        pumpLayerApp,
        setUpLayerApp,
        settleLayerApp;

/// The layer harness's windows, named with the × this file's test names
/// use.
final _windows = [
  for (final w in layerWindows)
    LayerWindow(
      w.name.replaceAll('x', '×'),
      w.size,
      w.platform,
      w.top,
      w.bottom,
    ),
];

/// A window too short for Search to stay above the cards: it heads them.
/// (Its tests have always run on the test binding's own platform, Android,
/// not on a desktop's.)
const _short = LayerWindow(
  '1280×400',
  Size(1280, 400),
  TargetPlatform.android,
  0,
  0,
);

/// A picture read: low and wide, so two cards and the add card fit.
OcrEntry _picture(String id, String line) => OcrEntry(
  id: id,
  imageBytes: Uint8List.fromList(
    image.encodePng(image.Image(width: 1600, height: 100)),
  ),
  blocks: [
    [line],
  ],
  phase: OcrPhase.done,
);

class _Ocr extends OcrToolController {
  @override
  OcrToolState build() => OcrToolState(
    entries: [
      _picture('old', 'Opening hours 9-18'),
      _picture('new', 'Closed on holidays'),
    ],
  );
}

/// The layer rule (DESIGN.md §4; owner, 2026-11-24) on the card tools: the
/// OCR tool, Translate and Scribe, drawn with real fonts in the app's shell.
/// Measured on visible boxes (a pill's outline, Search's and a card's fill):
/// R1, the top bar to the first layer under it, 8; R2, between layers, 8;
/// R3, the last layer (or the top bar) to the first card, 16; R4, 16 at the
/// sides; R5, cards from the top of their list, oldest first, the list read
/// down; R6, Search a layer pinned above the cards, heading them only on a
/// short window; R7, Search the shared 36 px field. Cards 16 apart.
void main() {
  setUpAll(setUpLayerApp);

  /// The tool at [route] in the whole app: no provider, the OCR model
  /// ready, the minimum-size gate off (the short windows are below it).
  Future<ProviderContainer> pumpTool(
    WidgetTester tester,
    LayerWindow window,
    String route, {
    List<Override> overrides = const [],
    Future<void> Function(AppDatabase db)? seed,
  }) async {
    final app = await pumpLayerApp(
      tester,
      window,
      route,
      withProvider: false,
      minimumSizeGate: false,
      overrides: [
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        ocrServiceProvider.overrideWithValue(
          OcrService(resolveModel: () async => null),
        ),
        ...overrides,
      ],
      seed: seed == null ? null : (_, db) => seed(db),
    );
    addTearDown(() => closeLayerApp(tester, app));
    return app.container;
  }

  Future<void> translateSeed(AppDatabase db) => SettingsRepo(db).setString(
    'translate.history',
    jsonEncode([
      {'id': '1', 'src': 'Good morning', 'tgt': '早上好'},
      {'id': '2', 'src': 'Where is the station?', 'tgt': '车站在哪里？'},
    ]),
  );
  Future<void> scribeSeed(AppDatabase db) => SettingsRepo(db).setString(
    'scribe.history',
    jsonEncode([
      {
        'id': 'a',
        'input': 'Meeting notes from Monday about the trip.',
        'title': 'Trip meeting',
        'expanded': false,
      },
      {'id': 'b', 'input': 'Draft email to the hotel.', 'title': 'Hotel email'},
    ]),
  );

  Finder ocrCard(String id) => find.byKey(ValueKey('ocr-card-$id'));
  final search = find.byType(HistorySearchField);
  final pills = find.byWidgetPredicate((widget) => widget is MenuPickerField);
  Finder byTypeName(String name) =>
      find.byWidgetPredicate((widget) => widget.runtimeType.toString() == name);

  for (final window in _windows) {
    testWidgets('OCR tool, ${window.name}: the cards from the top, under the '
        'top bar or Search', (tester) async {
      debugDefaultTargetPlatformOverride = window.platform;
      try {
        await pumpTool(
          tester,
          window,
          '/tools/ocr',
          overrides: [ocrToolControllerProvider.overrideWith(_Ocr.new)],
        );
        final add = find.byKey(const ValueKey('ocr-add-card'));
        // R5: it opens on its newest card and the add card.
        final opened = list(tester, ocrCard('old')).position;
        expect(opened.pixels, opened.maxScrollExtent);
        Future<void> cardsFrom(double top, String state) async {
          await listTop(tester, ocrCard('old'));
          final cards = [
            tester.getRect(ocrCard('old')),
            tester.getRect(ocrCard('new')),
            tester.getRect(add),
          ];
          expectGap(top, cards[0].top, 16, '$state: R3, the first card');
          expectGap(cards[0].bottom, cards[1].top, 16, '$state: card gap');
          expectGap(cards[1].bottom, cards[2].top, 16, '$state: add card');
          expectSides(tester, OcrScreen, cards[0], '$state: R4, a card');
          expectDown(tester, ocrCard('old'), '$state: R5');
        }

        final bar = topBar(tester, OcrScreen);
        await cardsFrom(bar.bottom, 'Search closed');

        await tester.tap(find.byType(HistorySearchToggle));
        await settleLayerApp(tester);
        final field = tester.getRect(search);
        expectGap(bar.bottom, field.top, 8, 'R1, Search');
        expectSearch(tester, OcrScreen, pinned: true);
        await cardsFrom(field.bottom, 'Search open');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('Translate, ${window.name}: the language pickers, Search and '
        'the cards', (tester) async {
      debugDefaultTargetPlatformOverride = window.platform;
      try {
        await pumpTool(tester, window, '/tools/translate', seed: translateSeed);
        final cards = byTypeName('_TextTranslationCard');
        Future<void> cardsFrom(double top, String state) async {
          await listTop(tester, cards.first);
          final rects = [
            for (final element in cards.evaluate())
              tester.getRect(find.byElementPredicate((e) => e == element)),
          ]..sort((a, b) => a.top.compareTo(b.top));
          // Two cards, then the blank card.
          expect(rects, hasLength(3), reason: state);
          expectGap(top, rects[0].top, 16, '$state: R3, the first card');
          expectGap(rects[0].bottom, rects[1].top, 16, '$state: card gap');
          expectGap(rects[1].bottom, rects[2].top, 16, '$state: blank card');
          expectSides(tester, TranslateScreen, rects[0], '$state: R4, a card');
          expectDown(tester, cards.first, '$state: R5');
        }

        final bar = topBar(tester, TranslateScreen);
        final pickers = union(tester, pills);
        expectGap(bar.bottom, pickers.top, 8, 'R1, the language pickers');
        await cardsFrom(pickers.bottom, 'Search closed');

        await tester.tap(find.byType(HistorySearchToggle));
        await settleLayerApp(tester);
        expect(union(tester, pills), pickers, reason: 'the bar stays');
        final field = tester.getRect(search);
        expectGap(pickers.bottom, field.top, 8, 'R2, Search');
        expectSearch(tester, TranslateScreen, pinned: true);
        await cardsFrom(field.bottom, 'Search open');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('Scribe, ${window.name}: the cards under the top bar or '
        'Search, 16 apart', (tester) async {
      debugDefaultTargetPlatformOverride = window.platform;
      try {
        await pumpTool(tester, window, '/tools/summarize', seed: scribeSeed);
        Future<void> cardsFrom(double top, String state) async {
          await listTop(tester, find.byKey(const ValueKey('a')));
          final first = tester.getRect(find.byKey(const ValueKey('a')));
          final second = tester.getRect(find.byKey(const ValueKey('b')));
          // The + by its drawn disc (owner, 2026-11-28, XC-72.2 A).
          final add = addDisc(tester, scribeAdd);
          expectGap(top, first.top, 16, '$state: R3, the first card');
          expectGap(first.bottom, second.top, 16, '$state: card gap');
          expectGap(second.bottom, add.top, 16, '$state: +');
          expectSides(tester, ScribeScreen, first, '$state: R4, a card');
          expectDown(tester, find.byKey(const ValueKey('a')), '$state: R5');
        }

        final bar = topBar(tester, ScribeScreen);
        await cardsFrom(bar.bottom, 'Search closed');

        await tester.tap(find.byType(HistorySearchToggle));
        await settleLayerApp(tester);
        final field = tester.getRect(search);
        expectGap(bar.bottom, field.top, 8, 'R1, Search');
        expectSearch(tester, ScribeScreen, pinned: true);
        await cardsFrom(field.bottom, 'Search open');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  // The round + under Translate's and Scribe's cards is placed by its drawn
  // 40 px disc: 16 px under the last card and 16 px over the list's end, its
  // 48 px target, centred on the disc, reaching 4 px into those gaps, as a
  // chip's does; a greyed + (Translate's under its blank card) keeps that
  // place (owner, 2026-11-28, XC-72.2 A).
  group('XC-72.2: the + by its drawn disc', () {
    for (final window in _windows) {
      testWidgets('Scribe, ${window.name}', (tester) async {
        debugDefaultTargetPlatformOverride = window.platform;
        try {
          await pumpTool(tester, window, '/tools/summarize', seed: scribeSeed);
          final note = find.byKey(const ValueKey('b'));
          await listEnd(tester, note);
          expectAdd(
            tester,
            scribeAdd,
            above: tester.getRect(note).bottom,
            end: contentEnd(tester, note),
            reason: 'Scribe',
          );
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });

      testWidgets('Translate, ${window.name}: greyed under the blank card', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = window.platform;
        try {
          await pumpTool(
            tester,
            window,
            '/tools/translate',
            seed: translateSeed,
          );
          final cards = byTypeName('_TextTranslationCard');
          await listEnd(tester, cards.first);
          final blank = [
            for (final element in cards.evaluate())
              tester.getRect(find.byElementPredicate((e) => e == element)),
          ].reduce((a, b) => a.bottom > b.bottom ? a : b);
          expect(
            tester.widget<IconButton>(translateAdd).onPressed,
            isNull,
            reason: 'greyed while the blank card is listed',
          );
          expectAdd(
            tester,
            translateAdd,
            above: blank.bottom,
            end: contentEnd(tester, cards.first),
            reason: 'Translate',
          );
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  });

  group('XC-72.2: with Search finding nothing, the + under No matches', () {
    final window = _windows.firstWhere((w) => w.name == '1280×800');
    for (final (name, route, screen) in [
      ('Scribe', '/tools/summarize', ScribeScreen),
      ('Translate', '/tools/translate', TranslateScreen),
    ]) {
      testWidgets(name, (tester) async {
        debugDefaultTargetPlatformOverride = window.platform;
        try {
          await pumpTool(
            tester,
            window,
            route,
            seed: name == 'Scribe' ? scribeSeed : translateSeed,
          );
          await tester.tap(find.byType(HistorySearchToggle));
          await settleLayerApp(tester);
          await tester.enterText(
            find.descendant(of: search, matching: find.byType(EditableText)),
            'zzz',
          );
          await settleLayerApp(tester);
          final none = find.descendant(
            of: find.byType(screen),
            matching: find.text('No matches'),
          );
          expect(none, findsOneWidget);
          final add = name == 'Scribe' ? scribeAdd : translateAdd;
          expectGap(
            tester.getRect(none).bottom,
            addDisc(tester, add).top,
            16,
            '$name: the disc 16 px under the last layer',
          );
          expect(tester.getRect(add).height, moreOrLessEquals(48));
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }

    testWidgets("Translate: a lifted last card's shadow is its surface's", (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = window.platform;
      try {
        await pumpTool(tester, window, '/tools/translate', seed: translateSeed);
        // Search hides the blank card: the last card listed can be lifted.
        await tester.tap(find.byType(HistorySearchToggle));
        await settleLayerApp(tester);
        await tester.enterText(
          find.descendant(of: search, matching: find.byType(EditableText)),
          'o',
        );
        await settleLayerApp(tester);
        final cards = byTypeName('_TextTranslationCard');
        expect(cards, findsNWidgets(2));
        final handle = find
            .descendant(
              of: find.byKey(const ValueKey('2')),
              matching: find.byType(TranslateDragHandle),
            )
            .first;
        final start = tester.getCenter(handle);
        final gesture = await tester.startGesture(
          start,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump(const Duration(milliseconds: 30));
        for (var i = 1; i <= 4; i++) {
          await gesture.moveTo(start - Offset(0, 5.0 * i));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pump(const Duration(milliseconds: 400));
        final lifted = find.byWidgetPredicate(
          (widget) =>
              widget is Material &&
              widget.elevation > 0 &&
              widget.borderRadius == BorderRadius.circular(AppRadius.md),
        );
        expect(lifted, findsOneWidget);
        final card = find.descendant(
          of: find.ancestor(of: lifted, matching: find.byType(Stack)).first,
          matching: byTypeName('_TextTranslationCard'),
        );
        expect(
          tester.getRect(lifted).bottom,
          moreOrLessEquals(tester.getRect(card).bottom, epsilon: 0.5),
        );
        await gesture.up();
        await tester.pumpAndSettle();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('R6: on a short window Search heads the cards, the same gaps', () {
    testWidgets('OCR tool', (tester) async {
      await pumpTool(
        tester,
        _short,
        '/tools/ocr',
        overrides: [ocrToolControllerProvider.overrideWith(_Ocr.new)],
      );
      await tester.tap(find.byType(HistorySearchToggle));
      await settleLayerApp(tester);
      // At the list's top, where it may open on its newest card.
      await listTop(tester, ocrCard('old'));
      final field = tester.getRect(search);
      expectGap(topBar(tester, OcrScreen).bottom, field.top, 8, 'R1');
      expectGap(field.bottom, tester.getRect(ocrCard('old')).top, 16, 'R3');
      expectSearch(tester, OcrScreen, pinned: false);
    });

    testWidgets('Translate', (tester) async {
      await pumpTool(tester, _short, '/tools/translate', seed: translateSeed);
      await tester.tap(find.byType(HistorySearchToggle));
      await settleLayerApp(tester);
      final pickers = union(tester, pills);
      final field = tester.getRect(search);
      expectGap(topBar(tester, TranslateScreen).bottom, pickers.top, 8, 'R1');
      expectGap(pickers.bottom, field.top, 8, 'R2');
      final first = byTypeName('_TextTranslationCard').first;
      expectGap(field.bottom, tester.getRect(first).top, 16, 'R3');
      expectSearch(tester, TranslateScreen, pinned: false);
    });

    testWidgets('Translate, the language bar heading the list too', (
      tester,
    ) async {
      // Run on the test binding's own platform, as it always has.
      const tiny = LayerWindow(
        '640×180',
        Size(640, 180),
        TargetPlatform.android,
        0,
        0,
      );
      await pumpTool(tester, tiny, '/tools/translate', seed: translateSeed);
      final bar = topBar(tester, TranslateScreen);
      final first = byTypeName('_TextTranslationCard').first;
      expect(
        find.ancestor(of: pills.first, matching: find.byType(Scrollable)),
        findsWidgets,
        reason: 'the pickers head the list',
      );
      final pickers = union(tester, pills);
      expectGap(bar.bottom, pickers.top, 8, 'R1');
      expectGap(pickers.bottom, tester.getRect(first).top, 16, 'R3');
      await tester.tap(find.byType(HistorySearchToggle));
      await settleLayerApp(tester);
      // The focused field is brought into view; measured at the list's top.
      await listTop(tester, first);
      final shownPickers = union(tester, pills);
      final field = tester.getRect(search);
      expectGap(shownPickers.bottom, field.top, 8, 'R2');
      expectGap(field.bottom, tester.getRect(first).top, 16, 'R3, Search');
    });

    testWidgets('Scribe', (tester) async {
      await pumpTool(tester, _short, '/tools/summarize', seed: scribeSeed);
      await tester.tap(find.byType(HistorySearchToggle));
      await settleLayerApp(tester);
      final field = tester.getRect(search);
      expectGap(topBar(tester, ScribeScreen).bottom, field.top, 8, 'R1');
      final first = tester.getRect(find.byKey(const ValueKey('a')));
      expectGap(field.bottom, first.top, 16, 'R3');
      expectSearch(tester, ScribeScreen, pinned: false);
    });
  });

  // A phone whose list, with the keyboard up, is shorter than Search's
  // pinned height: the keyboard opened for Search must not move it, which
  // would take its focus and close the keyboard again.
  group('R6: the keyboard never moves Search', () {
    const phone = LayerWindow(
      '390×700',
      Size(390, 700),
      TargetPlatform.android,
      24,
      16,
    );
    for (final (name, screen, route) in [
      ('OCR tool', OcrScreen, '/tools/ocr'),
      ('Translate', TranslateScreen, '/tools/translate'),
      ('Scribe', ScribeScreen, '/tools/summarize'),
    ]) {
      testWidgets(name, (tester) async {
        debugDefaultTargetPlatformOverride = phone.platform;
        try {
          await pumpTool(
            tester,
            phone,
            route,
            overrides: [
              if (screen == OcrScreen)
                ocrToolControllerProvider.overrideWith(_Ocr.new),
            ],
            seed: switch (route) {
              '/tools/translate' => translateSeed,
              '/tools/summarize' => scribeSeed,
              _ => null,
            },
          );
          await tester.tap(find.byType(HistorySearchToggle));
          await settleLayerApp(tester);
          expectSearch(tester, screen, pinned: true);
          final editable = find.descendant(
            of: search,
            matching: find.byType(EditableText),
          );
          expect(
            tester.state<EditableTextState>(editable).widget.focusNode.hasFocus,
            isTrue,
          );
          tester.view.viewInsets = const FakeViewPadding(bottom: 330);
          await settleLayerApp(tester);
          // Search and the cards now have less room than Search stays
          // above the cards in.
          final cards = find
              .descendant(
                of: find.byType(screen),
                matching: find.byWidgetPredicate(
                  (widget) =>
                      widget is Scrollable && widget.axis == Axis.vertical,
                ),
              )
              .evaluate()
              .map(
                (e) => tester.getRect(find.byElementPredicate((x) => x == e)),
              )
              .reduce((a, b) => a.height > b.height ? a : b);
          expect(
            cards.bottom - (tester.getRect(search).top - 8),
            lessThan(HistorySearchField.pinnedMinHeight),
          );
          expectSearch(tester, screen, pinned: true);
          expect(
            tester.state<EditableTextState>(editable).widget.focusNode.hasFocus,
            isTrue,
          );
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  });
}

/// Scribe's and Translate's round + (the IconButton, its 48 px target).
final scribeAdd = find.ancestor(
  of: find.byIcon(AppIcons.add),
  matching: find.byType(IconButton),
);
final translateAdd = find.descendant(
  of: find.byKey(const ValueKey('translate.add')),
  matching: find.byType(IconButton),
);

/// [add]'s drawn disc: the button's 40 px Material, filled, or holding the
/// greyed ring.
Rect addDisc(WidgetTester tester, Finder add) => tester.getRect(
  find.descendant(of: add, matching: find.byType(Material)).first,
);

/// XC-72.2 A: [add]'s disc 16 px under [above] and over [end], 40 px; its
/// target 48 px, centred on it, 4 px into each gap.
void expectAdd(
  WidgetTester tester,
  Finder add, {
  required double above,
  required double end,
  required String reason,
}) {
  final disc = addDisc(tester, add);
  final target = tester.getRect(add);
  expect(disc.height, moreOrLessEquals(40), reason: '$reason: the disc');
  expectGap(above, disc.top, 16, '$reason: the disc under the last card');
  expectGap(disc.bottom, end, 16, "$reason: the disc over the list's end");
  expect(target.height, moreOrLessEquals(48), reason: '$reason: the target');
  expect(target.center.dy, moreOrLessEquals(disc.center.dy), reason: reason);
  expectGap(above, target.top, 12, '$reason: the target in the gap');
}

/// The list holding [card] at its end.
Future<void> listEnd(WidgetTester tester, Finder card) async {
  final position = list(tester, card).position;
  position.jumpTo(position.maxScrollExtent);
  await tester.pump();
}

/// Where the content of [card]'s list ends, past its bottom padding, in
/// global coordinates: the viewport's top, plus its slivers' extents, less
/// the scroll.
double contentEnd(WidgetTester tester, Finder card) {
  final scrollable = find
      .ancestor(of: card, matching: find.byType(Scrollable))
      .first;
  final viewport = tester.renderObject<RenderViewport>(
    find.descendant(of: scrollable, matching: find.byType(Viewport)).first,
  );
  var extent = 0.0;
  for (var child = viewport.firstChild; child != null;) {
    extent += child.geometry!.scrollExtent;
    child = viewport.childAfter(child);
  }
  return viewport.localToGlobal(Offset.zero).dy +
      extent -
      list(tester, card).position.pixels;
}

void expectGap(double above, double below, double gap, String reason) =>
    expect(below - above, moreOrLessEquals(gap, epsilon: 0.5), reason: reason);

/// The tool's top bar.
Rect topBar(WidgetTester tester, Type screen) => tester.getRect(
  find.descendant(of: find.byType(screen), matching: find.byType(AppBar)),
);

/// The union of [finder]'s boxes: the language pickers.
Rect union(WidgetTester tester, Finder finder) => finder
    .evaluate()
    .map(
      (element) => tester.getRect(find.byElementPredicate((e) => e == element)),
    )
    .reduce((a, b) => a.expandToInclude(b));

/// R4: [box] 16 in from the sides of the page under [screen]'s top bar.
void expectSides(WidgetTester tester, Type screen, Rect box, String reason) {
  final page = topBar(tester, screen);
  expectGap(page.left, box.left, 16, '$reason, start');
  expectGap(box.right, page.right, 16, '$reason, end');
}

/// The list holding [card].
ScrollableState list(WidgetTester tester, Finder card) =>
    tester.state<ScrollableState>(
      find.ancestor(of: card, matching: find.byType(Scrollable)).first,
    );

/// The list holding [card] at its top, where R3 is measured: a list taller
/// than the window may open on its newest card (R5).
Future<void> listTop(WidgetTester tester, Finder card) async {
  list(tester, card).position.jumpTo(0);
  await tester.pump();
}

/// R5: [card]'s list is read down, not built from its bottom.
void expectDown(WidgetTester tester, Finder card, String reason) => expect(
  tester
      .state<ScrollableState>(
        find.ancestor(of: card, matching: find.byType(Scrollable)).first,
      )
      .axisDirection,
  AxisDirection.down,
  reason: reason,
);

/// R6 and R7: Search above the cards' list ([pinned]) or heading it, the
/// shared 36 px field, 16 in from the sides.
void expectSearch(WidgetTester tester, Type screen, {required bool pinned}) {
  final search = find.byType(HistorySearchField);
  expect(search, findsOneWidget);
  expect(
    find.ancestor(
      of: search,
      matching: find.byWidgetPredicate(
        (widget) => widget is Scrollable && widget.axis == Axis.vertical,
      ),
    ),
    pinned ? findsNothing : findsOneWidget,
    reason: pinned ? 'R6: Search pinned' : 'R6: Search heads the list',
  );
  final field = tester.getRect(search);
  expect(field.height, moreOrLessEquals(HistorySearchField.minHeight));
  expectSides(tester, screen, field, 'R4, Search');
}
