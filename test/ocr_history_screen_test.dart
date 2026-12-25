import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/translate/translate_card_bars.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/following_list_view.dart'
    show ScrollToBottomButton;
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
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

/// A card read, its picture wide and low by default, so several fit the
/// list: a picture spans its card (owner, 2026-11-24).
OcrEntry _card(String id, List<String> lines, {Uint8List? picture}) => OcrEntry(
  id: id,
  imageBytes: picture ?? _png(160, 30),
  blocks: [lines],
  phase: OcrPhase.done,
);

/// The OCR tool holding [entries]; [add] lists another, as a pick does.
class _History extends OcrToolController {
  _History(this.entries);
  final List<OcrEntry> entries;

  @override
  OcrToolState build() => OcrToolState(entries: entries);

  void add(OcrEntry entry) =>
      state = OcrToolState(entries: [...state.entries, entry]);

  /// The cards as they are read from the history at launch, or none.
  void replace(List<OcrEntry> entries) =>
      state = OcrToolState(entries: entries);
}

/// A store whose picture and its shape come in a little after they are
/// asked for, as a file read does.
class _SlowStore extends AttachmentStore {
  _SlowStore(super.db, this.picture);
  final Uint8List picture;
  var shapes = 0;

  @override
  Future<Uint8List?> bytesOf(String id) async {
    await Future<void>.delayed(const Duration(milliseconds: 60));
    return picture;
  }

  @override
  Future<ImageSize?> dimensionsOf(String id) async {
    await Future<void>.delayed(const Duration(milliseconds: 90));
    shapes++;
    return imageDimensions(picture);
  }
}

/// Owner, 2026-11-23: the OCR tool lists the pictures it read as cards, as
/// Translate does, with Search through their text.
void main() {
  late AppDatabase db;
  late ProviderContainer container;

  Future<void> pump(
    WidgetTester tester,
    List<OcrEntry> entries, {
    Size size = const Size(800, 1200),
    AttachmentStore Function(AppDatabase db)? store,
    bool settle = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrToolControllerProvider.overrideWith(() => _History(entries)),
        ocrServiceProvider.overrideWithValue(
          OcrService(resolveModel: () async => null),
        ),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        if (store != null) attachmentStoreProvider.overrideWithValue(store(db)),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    if (!settle) return;
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  Finder card(String id) => find.byKey(ValueKey('ocr-card-$id'));

  // TR-41 line 6 C (owner, 2026-11-24): a card taller than the list opens
  // from its top bar, as it shows right after a pick.
  void expectBarInList(WidgetTester tester, String id) {
    final bar = find.descendant(
      of: card(id),
      matching: find.byKey(const ValueKey('ocr-detected-text')),
    );
    expect(bar, findsOneWidget);
    final list = tester.getRect(find.byType(ListView));
    final button = tester.getRect(bar);
    expect(button.top, greaterThanOrEqualTo(list.top - 0.5));
    expect(button.bottom, lessThanOrEqualTo(list.bottom + 0.5));
  }

  testWidgets('Search keeps the cards whose text matches', (tester) async {
    await pump(tester, [
      _card('a', ['Train to Paris', 'Platform 4']),
      _card('b', ['Menu: soup of the day']),
      _card('c', ['TRAIN TIMES']),
    ]);
    expect(find.byType(HistorySearchField), findsNothing);
    await tester.tap(find.byType(HistorySearchToggle));
    await tester.pump();
    final field = find.descendant(
      of: find.byType(HistorySearchField),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, 'train');
    await tester.pump();
    expect(card('a'), findsOneWidget);
    expect(card('b'), findsNothing);
    expect(card('c'), findsOneWidget, reason: 'whatever its case');
    await tester.enterText(field, 'soup');
    await tester.pump();
    expect(card('a'), findsNothing);
    expect(card('b'), findsOneWidget);
    await tester.enterText(field, 'nowhere');
    await tester.pump();
    expect(find.text(_en.historyNoMatches), findsOneWidget);
    expect(card('a'), findsNothing);
    // Closing Search shows every card again.
    await tester.tap(find.byType(HistorySearchToggle));
    await tester.pump();
    expect(find.byType(HistorySearchField), findsNothing);
    for (final id in ['a', 'b', 'c']) {
      expect(card(id), findsOneWidget, reason: id);
    }
  });

  testWidgets('no pictures yet: the picker, and no Search', (tester) async {
    await pump(tester, const []);
    expect(find.text(_en.ocrToolPickerGuidance), findsOneWidget);
    expect(find.byType(HistorySearchToggle), findsNothing);
    expect(find.byKey(const ValueKey('ocr-add-card')), findsNothing);
  });

  // The layer rule (DESIGN.md §4, R5; owner, 2026-11-24): the list is read
  // down, so a short one sits under the top bar, and it opens on its end in
  // its first frame, as the list built from its bottom did, not at its top
  // and then scrolled.
  testWidgets('the list opens on its newest card and the add card in its '
      'first frame', (tester) async {
    await pump(
      tester,
      [
        for (var i = 0; i < 8; i++)
          _card('c$i', ['Card $i'], picture: _png(160, 120)),
      ],
      size: const Size(800, 900),
      settle: false,
    );
    final list = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    );
    expect(list.axisDirection, AxisDirection.down);
    expect(list.position.maxScrollExtent, greaterThan(0));
    expect(list.position.pixels, list.position.maxScrollExtent);
    expect(
      find.byKey(const ValueKey('ocr-add-card')).hitTestable(),
      findsOneWidget,
    );
    expect(card('c0').hitTestable(), findsNothing);
  });

  testWidgets('the newest card is at the bottom, above the card that adds a '
      'picture', (tester) async {
    await pump(tester, [
      _card('old', ['First']),
      _card('new', ['Second']),
    ]);
    final add = tester.getRect(find.byKey(const ValueKey('ocr-add-card')));
    expect(add.top, greaterThan(tester.getRect(card('new')).bottom));
    expect(
      tester.getRect(card('new')).top,
      greaterThan(tester.getRect(card('old')).bottom),
    );
  });

  testWidgets('a new picture taller than the list shows from its top: the '
      'picture and its controls', (tester) async {
    await pump(tester, [
      _card('old', ['First']),
    ], size: const Size(800, 600));
    // As a pick adds it: being read.
    (container.read(ocrToolControllerProvider.notifier) as _History).add(
      OcrEntry(id: 'new', imageBytes: _png(300, 600), phase: OcrPhase.working),
    );
    // Frames for the scroll; the sweep repeats, so the list never settles.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final top = tester.getRect(card('new')).top;
    final list = tester.getRect(find.byType(ListView));
    expect(top, moreOrLessEquals(list.top, epsilon: 1));
    expect(
      find
          .descendant(of: card('new'), matching: find.byType(CircleStopButton))
          .hitTestable(),
      findsOneWidget,
    );
    // Unmounted mid-scan: the sweep repeats while the card is read.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the history read at launch opens on the newest card, from '
      'its top bar when it is taller than the list (TR-41 line 6 C)', (
    tester,
  ) async {
    await pump(tester, const [], size: const Size(800, 600));
    (container.read(ocrToolControllerProvider.notifier) as _History).replace([
      _card('old', ['First']),
      _card('tall', [
        for (var i = 0; i < 40; i++) 'Line $i of a long page',
      ], picture: _png(300, 600)),
    ]);
    await tester.pumpAndSettle();
    expectBarInList(tester, 'tall');
    // The card that adds a picture is under it, a scroll away.
    expect(
      find.byKey(const ValueKey('ocr-add-card')).hitTestable(),
      findsNothing,
    );
  });

  group('the card being read is followed (owner, 2026-11-24)', () {
    /// A few cards read before, the list scrollable.
    List<OcrEntry> older() => [
      for (var i = 0; i < 4; i++) _card('old-$i', ['Older card $i']),
    ];

    _History history() =>
        container.read(ocrToolControllerProvider.notifier) as _History;

    /// Card [id] taller, as a reading that changes it: its picture swapped
    /// for a tall one, still being read.
    void grow(String id) => history().replace([
      for (final entry in history().state.entries)
        entry.id == id ? entry.copyWith(imageBytes: _png(300, 600)) : entry,
    ]);

    Future<void> frames(WidgetTester tester) async {
      // The sweep repeats while a card is read: no settling.
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    ScrollPosition position(WidgetTester tester) => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          ),
        )
        .position;

    void expectWhole(WidgetTester tester, String id) {
      final rect = tester.getRect(card(id));
      final list = tester.getRect(find.byType(ListView));
      expect(rect.top, greaterThanOrEqualTo(list.top - 0.5), reason: id);
      expect(rect.bottom, lessThanOrEqualTo(list.bottom + 0.5), reason: id);
    }

    testWidgets('a picture added is kept in view while it is read, from its '
        'top once it grows taller than the list', (tester) async {
      await pump(tester, older(), size: const Size(800, 600));
      history().add(
        OcrEntry(id: 'new', imageBytes: _png(300, 60), phase: OcrPhase.working),
      );
      await frames(tester);
      expectWhole(tester, 'new');

      grow('new');
      await frames(tester);
      final top = tester.getRect(card('new')).top;
      expect(top, moreOrLessEquals(tester.getRect(find.byType(ListView)).top));
      expect(
        find
            .descendant(
              of: card('new'),
              matching: find.byType(CircleStopButton),
            )
            .hitTestable(),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a scroll by the user while it is read ends the follow; the '
        'next picture is followed again', (tester) async {
      await pump(tester, older(), size: const Size(800, 600));
      history().add(
        OcrEntry(id: 'new', imageBytes: _png(300, 60), phase: OcrPhase.working),
      );
      await frames(tester);
      expectWhole(tester, 'new');

      // The user goes up to an older card.
      final end = position(tester).pixels;
      await tester.drag(find.byType(ListView), const Offset(0, 150));
      await frames(tester);
      final left = position(tester).pixels;
      expect(left, lessThan(end - 50));
      grow('new');
      await frames(tester);
      expect(position(tester).pixels, left);

      // Another picture: followed again.
      history().add(
        OcrEntry(
          id: 'newer',
          imageBytes: _png(300, 60),
          phase: OcrPhase.working,
        ),
      );
      await frames(tester);
      expectWhole(tester, 'newer');
      expect(position(tester).pixels, greaterThan(left));
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('Search closes with the last card', (tester) async {
    await pump(tester, [
      _card('only', ['Alone']),
    ]);
    await tester.tap(find.byType(HistorySearchToggle));
    await tester.pump();
    expect(find.byType(HistorySearchField), findsOneWidget);
    final history =
        container.read(ocrToolControllerProvider.notifier) as _History;
    history.replace(const []);
    await tester.pump();
    history.add(_card('next', ['Again']));
    await tester.pump();
    expect(find.byType(HistorySearchField), findsNothing);
    expect(card('next'), findsOneWidget);
  });

  testWidgets('reopened on a newest card taller than the list, the tool '
      'shows it from its top bar (TR-41 line 6 C)', (tester) async {
    await pump(tester, [
      _card('old', ['First']),
      // A phone's screenshot: 9:20.
      _card('new', ['Second'], picture: _png(540, 1200)),
    ], size: const Size(390, 700));
    expect(
      tester.getSize(card('new')).height,
      greaterThan(tester.getSize(find.byType(ListView)).height),
    );
    expectBarInList(tester, 'new');
  });

  // TR-41 line 6 C has no exception for a card being read: the tool opened
  // again while its newest picture is read (Back during the read) shows
  // that card from its top too, its Stop in view, and its bar once the
  // read ends.
  for (final (name, size, picture, platform) in [
    (
      '1366x768, a 4:3 photo',
      const Size(1366, 768),
      (1200, 900),
      TargetPlatform.linux,
    ),
    (
      'a 390x844 phone, a 9:20 screenshot',
      const Size(390, 844),
      (540, 1200),
      TargetPlatform.android,
    ),
  ]) {
    testWidgets('reopened while its newest card is read ($name), the tool '
        'shows it from its top: its Stop, then its bar (TR-41 line 6 C)', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        await pump(tester, [
          _card('old', ['First']),
          OcrEntry(
            id: 'new',
            imageBytes: _png(picture.$1, picture.$2),
            phase: OcrPhase.working,
          ),
        ], size: size);
        // The card with the add card under it is taller than the list: the
        // list's end shows the card from its middle.
        final list = tester.getRect(find.byType(ListView));
        final stop = tester.getRect(
          find.descendant(
            of: card('new'),
            matching: find.byType(CircleStopButton),
          ),
        );
        expect(stop.top, greaterThanOrEqualTo(list.top - 0.5));
        expect(stop.bottom, lessThanOrEqualTo(list.bottom + 0.5));

        // The read ends while the tool is open.
        final history =
            container.read(ocrToolControllerProvider.notifier) as _History;
        history.replace([
          for (final entry in history.state.entries)
            entry.id == 'new'
                ? entry.copyWith(
                    phase: OcrPhase.done,
                    blocks: const [
                      ['Read'],
                    ],
                  )
                : entry,
        ]);
        for (var i = 0; i < 5; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        expectBarInList(tester, 'new');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('a newest card that fits opens whole, at the bottom, with the '
      'add card under it', (tester) async {
    await pump(tester, [
      _card('old', ['First']),
      _card('new', ['Second']),
    ], size: const Size(390, 844));
    expectBarInList(tester, 'new');
    final list = tester.getRect(find.byType(ListView));
    final add = tester.getRect(find.byKey(const ValueKey('ocr-add-card')));
    expect(add.bottom, lessThanOrEqualTo(list.bottom + 0.5));
    expect(tester.getRect(card('new')).bottom, lessThanOrEqualTo(add.top));
  });

  testWidgets("a history read at launch opens from the newest card's top "
      "bar when its picture's shape comes in late, and a scroll ends that", (
    tester,
  ) async {
    late _SlowStore slow;
    await pump(
      tester,
      const [],
      size: const Size(390, 700),
      store: (db) => slow = _SlowStore(db, _png(540, 1200)),
    );
    // The picture is in the store only: its shape is read after the card
    // is first laid out, square and short enough for the list; a phone's
    // screenshot, it then grows taller than the list.
    (container.read(ocrToolControllerProvider.notifier) as _History).replace([
      _card('old', ['First']),
      const OcrEntry(
        id: 'new',
        attachmentId: 'photo',
        blocks: [
          ['Second'],
        ],
        phase: OcrPhase.done,
      ),
    ]);
    // The store's reads are timers of the test's clock.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(slow.shapes, 1, reason: 'the shape was read');
    expect(
      tester.getSize(card('new')).height,
      greaterThan(tester.getSize(find.byType(ListView)).height),
    );
    expectBarInList(tester, 'new');
    // A scroll of the user's own is left where it is, whatever changes
    // after it.
    final held = tester.getRect(card('new')).top;
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    final after = tester.getRect(card('new')).top;
    expect(after, lessThan(held - 100), reason: 'the drag moved the list');
    final history = container.read(ocrToolControllerProvider.notifier);
    (history as _History).replace([
      ...container.read(ocrToolControllerProvider).entries,
    ]);
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(tester.getRect(card('new')).top, after);
  });

  // XC-69.7 A (owner, 2026-11-24): Translate's Scroll to bottom, on the
  // OCR history.
  testWidgets('scrolled up through older cards, Scroll to bottom shows, '
      'clear of the cards\' buttons, and takes the list back to the newest '
      'card and the add card', (tester) async {
    await pump(tester, [
      for (var i = 0; i < 8; i++)
        _card('c$i', ['Card $i'], picture: _png(160, 120)),
    ], size: const Size(800, 900));
    final arrow = find.byType(ScrollToBottomButton);
    expect(arrow, findsNothing, reason: 'at the bottom');
    await tester.drag(find.byType(ListView), const Offset(0, 600));
    await tester.pumpAndSettle();
    expect(arrow.hitTestable(), findsOneWidget);
    expect(findTooltip(_en.translateScrollToBottom), findsOneWidget);
    // Centred near the foot, or moved aside: never over a card's button.
    final at = tester.getRect(arrow);
    for (final control in tester.widgetList(
      find.byType(TranslateCardControl),
    )) {
      final rect = tester.getRect(find.byWidget(control));
      expect(rect.overlaps(at), isFalse, reason: '$rect under $at');
    }
    await tester.tap(arrow);
    // It holds the list at its end for a while as the cards there settle.
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final list = tester.state<ScrollableState>(find.byType(Scrollable).last);
    expect(list.position.pixels, list.position.maxScrollExtent);
    expect(arrow, findsNothing);
    expect(
      find.byKey(const ValueKey('ocr-add-card')).hitTestable(),
      findsOneWidget,
    );
  });
}
