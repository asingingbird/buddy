import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart' hide Agent;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_card_bars.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_card.dart';
import 'package:buddy/features/translate/translate_read_aloud.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/following_list_view.dart'
    show ScrollToBottomButton;
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

Uint8List _png(int width, int height) => Uint8List.fromList(
  img.encodePng(
    img.Image(width: width, height: height)..clear(img.ColorRgb8(40, 90, 160)),
  ),
);

/// Attachments held in memory. While [hold] is pending, every save after the
/// first waits for it, as a slow disk would.
class _Store extends AttachmentStore {
  _Store(super.db);
  final images = <String, Uint8List>{};
  final discarded = <String>[];
  Completer<void>? hold;
  var _saves = 0;

  @override
  Future<String> save({
    required Uint8List bytes,
    required String mime,
    int? width,
    int? height,
  }) async {
    final id = 'image-${_saves++}';
    if (_saves > 1) await hold?.future;
    images[id] = bytes;
    return id;
  }

  @override
  Future<void> discardIfUnreferenced(String id) async {
    discarded.add(id);
    images.remove(id);
  }

  @override
  Future<Uint8List?> bytesOf(String id) => SynchronousFuture(images[id]);

  @override
  Future<ImageSize?> dimensionsOf(String id) {
    final bytes = images[id];
    return SynchronousFuture(bytes == null ? null : imageDimensions(bytes));
  }

  @override
  Future<Attachment?> metadata(String id) => SynchronousFuture(
    images[id] == null
        ? null
        : Attachment(
            id: id,
            path: '',
            mime: 'image/png',
            bytes: images[id]!.length,
            refCount: 1,
            createdAt: 0,
          ),
  );
}

class _Translate extends TranslateController {
  @override
  TranslateState build() => const TranslateState(imageEntries: []);

  @override
  Future<void> translateImage(String entryId) async {}
}

/// Records the cards a tap on translate, or an image's Retry, asks for.
class _CountingTranslate extends _Translate {
  final translated = <String>[];

  @override
  Future<void> translate(String id) async => translated.add(id);

  @override
  Future<void> translateImage(String entryId) async => translated.add(entryId);
}

/// Holds an image's translation until [finish], as a slow model would.
class _HeldTranslation extends TranslateController {
  final finish = Completer<void>();

  @override
  TranslateState build() => TranslateState(
    entries: [
      for (var i = 0; i < 12; i++)
        TranslationEntry(id: 'text-$i', source: 'Card $i', order: i * 10.0),
    ],
    imageEntries: const [],
  );

  @override
  Future<void> setImage(String entryId, String attachmentId) async {
    void update(TranslatePhase phase, int done) {
      state = state.copyWith(
        imageEntries: [
          for (final entry in state.imageEntries)
            if (entry.id == entryId)
              entry.copyWith(
                attachmentId: attachmentId,
                phase: phase,
                batchesDone: done,
                batchesTotal: 2,
              )
            else
              entry,
        ],
      );
    }

    update(TranslatePhase.working, 0);
    await finish.future;
    update(TranslatePhase.working, 1);
  }
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

/// The file picker, returning [picked] (nothing: the dialog was cancelled).
class _Files extends FileSelectorPlatform {
  _Files(this.picked);
  final List<Uint8List> picked;
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => [
    for (final (index, bytes) in picked.indexed)
      XFile.fromData(bytes, name: 'picked-$index.png'),
  ];
}

void main() {
  late AppDatabase db;
  late _Store store;
  late ProviderContainer container;
  late AppLocalizations en;

  setUpAll(() async {
    en = await AppLocalizations.delegate.load(const Locale('en'));
  });

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = _Store(db);
    final picker = FileSelectorPlatform.instance;
    addTearDown(() => FileSelectorPlatform.instance = picker);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  void containerWith({TranslateController Function()? translate}) =>
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(store),
          translateControllerProvider.overrideWith(translate ?? _Translate.new),
          chatControllerProvider.overrideWith(_Chat.new),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.ready()),
          ),
          ocrServiceProvider.overrideWithValue(
            OcrService(resolveModel: () async => null),
          ),
        ],
      );

  TranslateController controller() =>
      container.read(translateControllerProvider.notifier);

  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(1200, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await tester.pump();
  }

  /// Lets image bytes decode: codecs run outside the widget fake clock.
  Future<void> settleImages(WidgetTester tester) async {
    for (var frame = 0; frame < 100; frame++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
    }
  }

  ScrollPosition listPosition(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(ReorderableListView),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  /// Runs a second of frames, so scroll animations play out.
  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Unmounts the screen while its controller is alive, as leaving a
  /// Translate page pushed over Tools does.
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  void seedTextCards(int count) {
    final ctl = controller();
    ctl.state = ctl.state.copyWith(
      entries: [
        for (var i = 0; i < count; i++)
          TranslationEntry(
            id: 'card-$i',
            source: 'Previous card $i',
            translation: '之前的卡片 $i',
            order: i.toDouble(),
          ),
        const TranslationEntry(id: 'blank'),
      ],
    );
  }

  Future<void> wheel(WidgetTester tester, double dy) async {
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(
      mouse.hover(tester.getCenter(find.byType(ReorderableListView))),
    );
    await tester.sendEventToBinding(mouse.scroll(Offset(0, dy)));
    await tester.pump();
  }

  testWidgets(
    'REG-222: a pick cancelled on an older card leaves the list there when '
    'an image translating below finishes a batch',
    (tester) async {
      FileSelectorPlatform.instance = _Files([_png(400, 300)]);
      containerWith(translate: _HeldTranslation.new);
      final held = controller() as _HeldTranslation;
      await pump(tester);
      final position = listPosition(tester);
      await tester.tap(findTooltip(en.ocrActionChooseImage).last);
      await frames(tester);
      await settleImages(tester);
      // Let the follow's settle window pass.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1300)),
      );
      await frames(tester);
      expect(position.extentAfter, lessThan(1));

      // Back to the first card, whose Choose image is cancelled.
      position.jumpTo(0);
      await tester.pump();
      FileSelectorPlatform.instance = _Files(const []);
      await tester.tap(findTooltip(en.ocrActionChooseImage).first);
      await frames(tester);
      expect(position.pixels, 0);

      held.finish.complete();
      await tester.pump();
      await frames(tester);
      expect(position.pixels, 0);
      await unmount(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  group('REG-234.1: a multi-image pick or drop arms the image follow once', () {
    List<Uint8List> threeImages() => [
      _png(400, 300),
      _png(300, 400),
      _png(200, 200),
    ];

    /// Runs frames, with real time for file reads, until [count] image cards
    /// are in.
    Future<void> untilImageCards(WidgetTester tester, int count) async {
      for (
        var frame = 0;
        frame < 100 && controller().state.imageEntries.length < count;
        frame++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(controller().state.imageEntries, hasLength(count));
    }

    /// Lets the cards in and the list's follow settle.
    Future<void> settleCards(WidgetTester tester, int count) async {
      await untilImageCards(tester, count);
      await frames(tester);
      await settleImages(tester);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1300)),
      );
      await frames(tester);
    }

    /// The first new card, being translated, whole in the list's view: the
    /// card followed (owner, 2026-11-24).
    void expectFirstCardShown(WidgetTester tester) {
      final id = controller().state.imageEntries.first.id;
      final card = tester.getRect(
        find.byWidgetPredicate(
          (widget) => widget is TranslateImageCard && widget.entry.id == id,
        ),
      );
      final list = tester.getRect(find.byType(ReorderableListView));
      expect(card.top, greaterThanOrEqualTo(list.top - 0.5));
      expect(card.bottom, lessThanOrEqualTo(list.bottom + 0.5));
    }

    /// The first new card is in and the list went to it, as REG-132's rule
    /// says, while the other images' saves wait on the store's hold.
    Future<void> expectFollowedFirstCard(
      WidgetTester tester,
      ScrollPosition position,
    ) async {
      await settleCards(tester, 1);
      expectFirstCardShown(tester);
    }

    /// After the first card, the wheel takes the list to the top; the rest of
    /// the saves and the batches after them leave it there.
    Future<void> expectScrollAwayKept(
      WidgetTester tester,
      ScrollPosition position,
    ) async {
      await wheel(tester, -100000);
      await frames(tester);
      expect(position.pixels, 0);

      store.hold!.complete();
      await settleCards(tester, 3);
      expect(position.pixels, 0);

      (controller() as _HeldTranslation).finish.complete();
      await tester.pump();
      await frames(tester);
      expect(position.pixels, 0);
    }

    testWidgets(
      'a 3-image pick from the first card goes to its first card, and a wheel '
      'scroll away while the others save ends the follow',
      (tester) async {
        store.hold = Completer<void>();
        FileSelectorPlatform.instance = _Files(threeImages());
        containerWith(translate: _HeldTranslation.new);
        await pump(tester);
        final position = listPosition(tester);
        expect(position.pixels, 0);
        await tester.tap(findTooltip(en.ocrActionChooseImage).first);
        await expectFollowedFirstCard(tester, position);
        await expectScrollAwayKept(tester, position);
        await unmount(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets(
      'a 3-image drop: a wheel scroll away while the others save ends the '
      'follow',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('reg234_1');
        addTearDown(() => dir.deleteSync(recursive: true));
        final uris = [
          for (final (index, bytes) in threeImages().indexed)
            (File('${dir.path}/photo-$index.png')..writeAsBytesSync(bytes)).uri,
        ];
        store.hold = Completer<void>();
        containerWith(translate: _HeldTranslation.new);
        await pump(tester);
        final position = listPosition(tester);

        /// The desktop_drop plugin's own channel message.
        Future<void> native(String method, Object arguments) async {
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            'desktop_drop',
            const StandardMethodCodec().encodeMethodCall(
              MethodCall(method, arguments),
            ),
            (_) {},
          );
          await tester.pump();
        }

        // The drag brings the blank card, the one drop zone, into view.
        final list = tester.getCenter(find.byType(ReorderableListView));
        await native('entered', [list.dx, list.dy]);
        await frames(tester);
        final blank = tester.getCenter(
          find.byKey(
            ValueKey(controller().state.entries.firstWhere(isBlankCard).id),
          ),
        );
        await native('updated', [blank.dx, blank.dy]);
        // GTK's order: the drag's leave comes first, then the drop.
        await native('exited', [blank.dx, blank.dy]);
        await native('performOperation_linux', [
          uris.join('\n'),
          [blank.dx, blank.dy],
        ]);
        await expectFollowedFirstCard(tester, position);
        await expectScrollAwayKept(tester, position);
        await unmount(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets(
      'a 3-image pick with no scroll away keeps following: its first card, '
      'still being translated, stays in view as the others come in',
      (tester) async {
        store.hold = Completer<void>();
        FileSelectorPlatform.instance = _Files(threeImages());
        containerWith(translate: _HeldTranslation.new);
        await pump(tester);
        final position = listPosition(tester);
        await tester.tap(findTooltip(en.ocrActionChooseImage).first);
        await expectFollowedFirstCard(tester, position);
        final first = position.pixels;

        store.hold!.complete();
        await settleCards(tester, 3);
        expect(position.pixels, greaterThanOrEqualTo(first));
        expectFirstCardShown(tester);

        (controller() as _HeldTranslation).finish.complete();
        await tester.pump();
        await frames(tester);
        expectFirstCardShown(tester);
        await unmount(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );
  });

  group('TR-27.1: right after Scroll to bottom, the list stays where', () {
    /// Scrolls a long list a little, so the arrow shows, and taps it.
    Future<ScrollPosition> scrollToBottom(WidgetTester tester) async {
      containerWith();
      seedTextCards(20);
      await pump(tester);
      final position = listPosition(tester);
      position.jumpTo(100);
      await tester.pump();
      await tester.tap(find.byType(ScrollToBottomButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(position.extentAfter, lessThan(1));
      return position;
    }

    testWidgets('the mouse wheel leaves it', (tester) async {
      final position = await scrollToBottom(tester);
      await wheel(tester, -400);
      final wheeled = position.pixels;
      expect(position.extentAfter, greaterThan(50));
      await frames(tester);
      expect(position.pixels, wheeled);
      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('Page Up leaves it', (tester) async {
      final position = await scrollToBottom(tester);
      // Page Up from a control in the list, through Flutter's ScrollAction.
      Focus.of(
        tester.element(
          find
              .descendant(
                of: find.descendant(
                  of: find.byKey(const ValueKey('card-19')),
                  matching: findTooltip(en.actionDelete),
                ),
                matching: find.byType(Icon),
              )
              .first,
        ),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await frames(tester);
      expect(position.extentAfter, greaterThan(50));
      final paged = position.pixels;
      await frames(tester);
      expect(position.pixels, paged);
      await unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });

  testWidgets('TR-27.2: + is enabled whenever there is no blank card', (
    tester,
  ) async {
    containerWith();
    final ctl = controller();
    ctl.state = ctl.state.copyWith(
      entries: const [
        TranslationEntry(id: 'a', source: 'Hello', translation: '你好', order: 1),
      ],
    );
    await pump(tester);
    final add = find.descendant(
      of: find.byKey(const ValueKey('translate.add')),
      matching: find.byType(IconButton),
    );
    bool enabled() => tester.widget<IconButton>(add).onPressed != null;
    expect(enabled(), isTrue);

    // Clearing the source keeps the card, with its translation, in place.
    ctl.clearEntry('a');
    await tester.pump();
    expect(ctl.state.entries.single.translation, '你好');
    expect(ctl.state.entries.any(isBlankCard), isFalse);
    expect(enabled(), isTrue);

    await tester.tap(add);
    await tester.pump();
    expect(ctl.state.entries.where(isBlankCard), hasLength(1));
    expect(enabled(), isFalse);
    await unmount(tester);
  });

  group('TR-27.3: the scroll-to-bottom arrow', () {
    testWidgets('shows when Translate opens at the top of a long list', (
      tester,
    ) async {
      containerWith();
      seedTextCards(20);
      await pump(tester);
      final position = listPosition(tester);
      expect(position.pixels, 0);
      expect(position.extentAfter, greaterThan(50));
      expect(find.byType(ScrollToBottomButton), findsOneWidget);
      await unmount(tester);
    });

    testWidgets('stays hidden when the list fits', (tester) async {
      containerWith();
      seedTextCards(1);
      await pump(tester);
      expect(listPosition(tester).extentAfter, lessThan(50));
      expect(find.byType(ScrollToBottomButton), findsNothing);
      await unmount(tester);
    });
  });

  group("TR-28: Scroll to bottom keeps clear of a card's controls", () {
    /// The arrow's centred place: AppSpacing.md above the list's foot.
    Rect centredPlace(WidgetTester tester) {
      final list = tester.getRect(find.byType(ReorderableListView));
      final arrow = tester.getSize(find.byType(ScrollToBottomButton));
      return Rect.fromLTWH(
        list.center.dx - arrow.width / 2,
        list.bottom - AppSpacing.md - arrow.height,
        arrow.width,
        arrow.height,
      );
    }

    /// Scrolls until [card] is built, then puts the centre of [target] in it
    /// at [y], and lets images decode and the arrow's move play out.
    Future<void> bringTo(
      WidgetTester tester,
      Finder card,
      Finder target,
      double y,
    ) async {
      final position = listPosition(tester);
      while (card.evaluate().isEmpty) {
        position.jumpTo(position.pixels + 100);
        await tester.pump();
      }
      await settleImages(tester);
      position.jumpTo(position.pixels + tester.getCenter(target).dy - y);
      await frames(tester);
    }

    /// Brings card [id]'s Delete under the arrow's centred place and taps its
    /// centre: the card goes from [ids] and the list stays where it was, while
    /// the arrow waited at the list's end side, level with that place.
    Future<void> tapDeleteUnderArrow(
      WidgetTester tester,
      String id,
      Iterable<String> Function() ids,
    ) async {
      final place = centredPlace(tester);
      final card = find.byKey(ValueKey(id));
      final delete = find.descendant(
        of: card,
        matching: find.byType(TranslateDeleteButton),
      );
      await bringTo(tester, card, delete, place.center.dy);
      expect(place.contains(tester.getCenter(delete)), isTrue);
      final position = listPosition(tester);
      final offset = position.pixels;
      final list = tester.getRect(find.byType(ReorderableListView));
      final arrow = tester.getRect(find.byType(ScrollToBottomButton));

      await tester.tapAt(tester.getCenter(delete));
      await frames(tester);
      expect(ids(), isNot(contains(id)));
      expect(position.pixels, offset);
      expect(arrow.right, moreOrLessEquals(list.right - AppSpacing.md));
      expect(arrow.center.dy, moreOrLessEquals(place.center.dy));
    }

    for (final size in const [Size(640, 360), Size(844, 390)]) {
      final name = '${size.width.toInt()}×${size.height.toInt()}';
      testWidgets("a tap on a text card's Delete under it deletes at $name", (
        tester,
      ) async {
        containerWith();
        seedTextCards(20);
        await pump(tester, size: size);
        // TR-27.3: it shows as Translate opens away from the bottom.
        expect(find.byType(ScrollToBottomButton), findsOneWidget);
        await tapDeleteUnderArrow(
          tester,
          'card-3',
          () => [for (final entry in controller().state.entries) entry.id],
        );
        await unmount(tester);
      });
    }

    testWidgets("a tap on an image card's Delete under it deletes at 640×360", (
      tester,
    ) async {
      containerWith();
      seedTextCards(20);
      store.images['image-a'] = _png(400, 300);
      final ctl = controller();
      ctl.state = ctl.state.copyWith(
        imageEntries: const [
          ImageEntry(
            id: 'image',
            attachmentId: 'image-a',
            phase: TranslatePhase.done,
            order: 2.5,
          ),
        ],
      );
      await pump(tester, size: const Size(640, 360));
      await tapDeleteUnderArrow(
        tester,
        'image',
        () => [for (final entry in controller().state.imageEntries) entry.id],
      );
      await unmount(tester);
    });

    testWidgets(
      "a stacked card's translation bar under it keeps it clear of Read, "
      'Clear and Copy at 390×844',
      (tester) async {
        containerWith();
        seedTextCards(20);
        await pump(tester, size: const Size(390, 844));
        final place = centredPlace(tester);
        final card = find.byKey(const ValueKey('card-3'));
        Finder inCard(Finder control) =>
            find.descendant(of: card, matching: control).last;
        final copy = inCard(find.byType(CopyButton));
        await bringTo(tester, card, copy, place.center.dy);
        expect(find.byType(ScrollToBottomButton), findsOneWidget);
        final arrow = tester.getRect(find.byType(ScrollToBottomButton));
        final controls = {
          'Read': inCard(find.byType(TranslateReadAloud)),
          'Clear': inCard(findTooltip(en.actionClear)),
          'Copy': copy,
        };
        for (final MapEntry(key: name, value: control) in controls.entries) {
          expect(
            arrow.overlaps(tester.getRect(control)),
            isFalse,
            reason: '$name ${tester.getRect(control)}, arrow $arrow',
          );
        }
        final list = tester.getRect(find.byType(ReorderableListView));
        expect(arrow.right, moreOrLessEquals(list.right - AppSpacing.md));
        expect(arrow.center.dy, moreOrLessEquals(place.center.dy));
        await unmount(tester);
      },
    );

    /// Checks the arrow covers none of the shown cards' controls.
    void expectClearOfControls(WidgetTester tester) {
      final arrow = tester.getRect(find.byType(ScrollToBottomButton));
      final controls = find.descendant(
        of: find.byType(ReorderableListView),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is IconButton ||
              widget is TranslateDragHandle ||
              widget is TranslateReadAloud ||
              widget is CopyButton,
        ),
      );
      for (final element in controls.evaluate()) {
        final box = element.renderObject! as RenderBox;
        final rect = MatrixUtils.transformRect(
          box.getTransformTo(null),
          Offset.zero & box.size,
        );
        expect(
          arrow.overlaps(rect),
          isFalse,
          reason: '${element.widget.runtimeType} $rect, arrow $arrow',
        );
      }
    }

    /// Whether a press at [target]'s centre reaches [listener] rather than
    /// the arrow.
    bool pressReaches(WidgetTester tester, Finder target, Finder listener) {
      final path = tester.hitTestOnBinding(tester.getCenter(target)).path;
      final reached = tester.renderObject(listener);
      return path.any((entry) => entry.target == reached);
    }

    for (final size in const [Size(640, 360), Size(844, 390)]) {
      final name = '${size.width.toInt()}×${size.height.toInt()}';
      testWidgets("a tap on a wide card's translate arrow under it translates "
          'at $name', (tester) async {
        containerWith(translate: _CountingTranslate.new);
        seedTextCards(20);
        await pump(tester, size: size);
        final place = centredPlace(tester);
        final card = find.byKey(const ValueKey('card-3'));
        final translate = find.descendant(
          of: card,
          matching: findTooltip(en.navTranslate),
        );
        await bringTo(tester, card, translate, place.center.dy);
        expect(place.contains(tester.getCenter(translate)), isTrue);
        expectClearOfControls(tester);
        // It moved along its row, not up.
        final arrow = tester.getRect(find.byType(ScrollToBottomButton));
        expect(arrow.center.dy, moreOrLessEquals(place.center.dy));
        final position = listPosition(tester);
        final offset = position.pixels;

        await tester.tapAt(tester.getCenter(translate));
        await tester.pump();
        expect((controller() as _CountingTranslate).translated, ['card-3']);
        expect(position.pixels, offset);
        await unmount(tester);
      });
    }

    for (final (size, layout) in const [
      (Size(320, 640), 'stacked'),
      (Size(390, 844), 'stacked'),
      (Size(640, 360), 'wide'),
    ]) {
      final name = '${size.width.toInt()}×${size.height.toInt()}';
      testWidgets("a $layout card's reorder handle under it keeps it clear at "
          '$name', (tester) async {
        containerWith();
        seedTextCards(20);
        await pump(tester, size: size);
        final place = centredPlace(tester);
        final card = find.byKey(const ValueKey('card-3'));
        final handle = find.descendant(
          of: card,
          matching: find.byType(TranslateDragHandle),
        );
        await bringTo(tester, card, handle, place.center.dy);
        expect(place.contains(tester.getCenter(handle)), isTrue);
        expectClearOfControls(tester);
        final arrow = tester.getRect(find.byType(ScrollToBottomButton));
        expect(arrow.center.dy, moreOrLessEquals(place.center.dy));
        // A press on the handle reaches its drag listener.
        expect(
          pressReaches(
            tester,
            handle,
            find.descendant(
              of: handle,
              matching: find.byType(ReorderableDragStartListener),
            ),
          ),
          isTrue,
        );
        await unmount(tester);
      });
    }

    testWidgets("a stacked card's top bar under it, with no room beside its "
        'actions, has it rise above them at 390×844', (tester) async {
      containerWith();
      seedTextCards(20);
      await pump(tester, size: const Size(390, 844));
      final place = centredPlace(tester);
      final card = find.byKey(const ValueKey('card-3'));
      // The top bar's actions, their row brought to the arrow's place.
      final actions = find.descendant(
        of: card,
        matching: find.byType(IconButton),
      );
      await bringTo(tester, card, actions.first, place.center.dy);
      final topBar = [
        for (final element in actions.evaluate())
          tester.getRect(find.byElementPredicate((e) => e == element)),
      ].where((rect) => rect.center.dy == place.center.dy).toList();
      expect(topBar, hasLength(5));
      expect(topBar.any((action) => action.overlaps(place)), isTrue);
      expectClearOfControls(tester);
      final arrow = tester.getRect(find.byType(ScrollToBottomButton));
      expect(arrow.bottom, lessThanOrEqualTo(topBar.first.top));
      await unmount(tester);
    });

    testWidgets("a tap on an image card's Retry under it retries at 640×360", (
      tester,
    ) async {
      containerWith(translate: _CountingTranslate.new);
      seedTextCards(20);
      store.images['image-a'] = _png(400, 300);
      final ctl = controller();
      ctl.state = ctl.state.copyWith(
        imageEntries: const [
          ImageEntry(
            id: 'image',
            attachmentId: 'image-a',
            phase: TranslatePhase.done,
            order: 2.5,
          ),
        ],
      );
      await pump(tester, size: const Size(640, 360));
      final place = centredPlace(tester);
      final card = find.byKey(const ValueKey('image'));
      final retry = find.descendant(
        of: card,
        matching: findTooltip(en.actionRetry),
      );
      await bringTo(tester, card, retry, place.center.dy);
      expect(place.contains(tester.getCenter(retry)), isTrue);
      expectClearOfControls(tester);
      final arrow = tester.getRect(find.byType(ScrollToBottomButton));
      expect(arrow.center.dy, moreOrLessEquals(place.center.dy));
      final position = listPosition(tester);
      final offset = position.pixels;

      await tester.tapAt(tester.getCenter(retry));
      await tester.pump();
      expect((controller() as _CountingTranslate).translated, ['image']);
      expect(position.pixels, offset);
      await unmount(tester);
    });

    // Owner, 2026-11-22: at the list's foot the arrow's circle was cut off
    // in a straight line where its area ends.
    testWidgets('at the list\'s foot the arrow\'s circle is drawn whole', (
      tester,
    ) async {
      containerWith();
      seedTextCards(20);
      await pump(tester, size: const Size(390, 844));
      await tester.pump(const Duration(milliseconds: 500));
      final arrow = tester.getRect(find.byType(ScrollToBottomButton));
      final view = tester.binding.renderViews.first;
      final layer = view.debugLayer! as OffsetLayer;
      // A strip under the circle's foot, 2 px tall: the outline under it is
      // drawn, darker than the page beside it.
      final strip = Rect.fromLTRB(
        arrow.left - 10,
        arrow.bottom,
        arrow.right + 10,
        arrow.bottom + 2,
      );
      final rgba = await tester.runAsync(() async {
        final image = await layer.toImage(strip, pixelRatio: 2);
        final data = await image.toByteData(format: ImageByteFormat.rawRgba);
        image.dispose();
        return data!;
      });
      final width = (strip.width * 2).round();
      int luma(int x) {
        final i = x * 4;
        return (rgba!.getUint8(i) +
                rgba.getUint8(i + 1) +
                rgba.getUint8(i + 2)) ~/
            3;
      }

      final under = luma(width ~/ 2), beside = luma(2);
      expect(
        under,
        lessThan(beside - 8),
        reason: 'under $under, beside $beside',
      );
      await unmount(tester);
    });

    // TR-28 line 2: it was placed after each frame and took a 200 ms
    // move there, so in a fling it sat on a control passing under it.
    for (final size in const [Size(390, 844), Size(844, 390)]) {
      final name = '${size.width.toInt()}×${size.height.toInt()}';
      testWidgets('while the list flings it covers no control in any frame at '
          '$name', (tester) async {
        containerWith();
        seedTextCards(20);
        await pump(tester, size: size);
        final list = find.byType(ReorderableListView);
        var checked = 0;
        for (final dy in const [-300.0, 300.0, -300.0, -200.0]) {
          await tester.fling(list, Offset(0, dy), 1000);
          for (var frame = 0; frame < 90; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            if (find.byType(ScrollToBottomButton).evaluate().isEmpty) continue;
            expectClearOfControls(tester);
            checked++;
          }
        }
        expect(checked, greaterThan(50));
        await unmount(tester);
      });
    }

    // REG-247 line 31: a wheel step scrolls the list without leaving it
    // scrolling at paint time, so the arrow took the at-rest 200 ms move
    // and sat on a control passing under it.
    for (final (step, every) in const [(20.0, 1), (100.0, 3)]) {
      testWidgets('while a mouse wheel turns $step px every ${every * 16} ms '
          'it covers no control in any frame at 390×844', (tester) async {
        containerWith();
        seedTextCards(20);
        await pump(tester, size: const Size(390, 844));
        final mouse = TestPointer(1, PointerDeviceKind.mouse);
        await tester.sendEventToBinding(
          mouse.hover(
            tester.getCenter(find.byType(ReorderableListView)) +
                const Offset(0, -40),
          ),
        );
        final position = listPosition(tester);
        final start = position.pixels;
        var checked = 0;
        for (var turn = 0; turn < 60; turn++) {
          await tester.sendEventToBinding(mouse.scroll(Offset(0, step)));
          for (var frame = 0; frame < every; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            if (find.byType(ScrollToBottomButton).evaluate().isEmpty) continue;
            expectClearOfControls(tester);
            checked++;
          }
        }
        expect(position.pixels, greaterThan(start + 1000));
        expect(checked, greaterThan(50));
        await unmount(tester);
      });
    }

    // TR-28 line 3: the arrow was moved only as it painted, so a screen
    // reader still found it, and drew its focus box, where it had been.
    // TR-28.2 (owner, 2026-11-11): while a drag or fling moves the list it
    // isn't there to find at all, and it shows where it is found once the
    // list stops.
    testWidgets(
      'a screen reader finds it where it is drawn after it moves at rest, '
      'and not at all in a held drag or a fling, at 390×844',
      (tester) async {
        final semantics = tester.ensureSemantics();
        containerWith();
        seedTextCards(20);
        await pump(tester, size: const Size(390, 844));
        final arrow = find.byType(ScrollToBottomButton);
        final read = find.bySemanticsLabel(en.translateScrollToBottom);
        final places = <Offset>{};
        var checked = 0;
        void expectFoundWhereDrawn(String when) {
          expect(arrow, findsOneWidget, reason: when);
          final drawn = tester.getRect(arrow);
          // The button's own node, which its InkWell's tap merges into.
          final node = tester.getSemantics(
            find.descendant(of: arrow, matching: find.byType(InkWell)),
          );
          expect(node.flagsCollection.isButton, isTrue);
          var found = node.rect;
          for (SemanticsNode? n = node; n != null; n = n.parent) {
            if (n.transform != null) {
              found = MatrixUtils.transformRect(n.transform!, found);
            }
          }
          expect(
            found,
            rectMoreOrLessEquals(drawn, epsilon: 0.5),
            reason: '$when: found $found, drawn $drawn',
          );
          places.add(drawn.center);
          checked++;
        }

        void expectGone(String when) {
          expect(arrow, findsNothing, reason: when);
          expect(read, findsNothing, reason: when);
        }

        // At rest: a Delete brought under its centred place moves it aside.
        final place = centredPlace(tester);
        final card = find.byKey(const ValueKey('card-3'));
        final delete = find.descendant(
          of: card,
          matching: find.byType(TranslateDeleteButton),
        );
        await bringTo(tester, card, delete, place.center.dy);
        expectFoundWhereDrawn('at rest');

        // A held drag, in steps, the list read while the finger is down.
        final list = find.byType(ReorderableListView);
        final drag = await tester.startGesture(
          tester.getRect(list).centerLeft + const Offset(40, 0),
        );
        for (var step = 0; step < 40; step++) {
          await drag.moveBy(const Offset(0, -20));
          await tester.pump(const Duration(milliseconds: 16));
          if (step > 0) expectGone('drag step $step');
        }
        await drag.up();
        await frames(tester);
        expectFoundWhereDrawn('after the drag');

        // A fling, read in every frame.
        final position = listPosition(tester);
        await tester.fling(list, const Offset(0, 300), 1000);
        var moving = 0;
        for (var frame = 0; frame < 90; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          if (position.isScrollingNotifier.value) {
            expectGone('fling frame $frame');
            moving++;
          } else {
            expectFoundWhereDrawn('fling frame $frame');
          }
        }
        expect(moving, greaterThan(10));
        expect(checked, greaterThan(10));
        // It did move.
        expect(places.length, greaterThan(1));
        await unmount(tester);
        semantics.dispose();
      },
    );
  });

  testWidgets(
    'REG-233.12: leaving Translate while picked images save keeps them all',
    (tester) async {
      FileSelectorPlatform.instance = _Files([
        _png(40, 30),
        _png(50, 30),
        _png(60, 30),
      ]);
      containerWith();
      store.hold = Completer<void>();
      await pump(tester);
      await tester.tap(findTooltip(en.ocrActionChooseImage).last);
      await tester.pump();
      // The first image is in; the second is still being saved.
      expect(controller().state.imageEntries, hasLength(1));

      await unmount(tester);
      store.hold!.complete();
      await tester.pump();
      expect(store.discarded, isEmpty);
      expect(
        [
          for (final entry in controller().state.imageEntries)
            entry.attachmentId,
        ],
        ['image-0', 'image-1', 'image-2'],
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  group('REG-223: the Move rule holds after the list scrolls', () {
    /// The Moves a screen reader lists for card [id]. The cards checked here
    /// carry a rule marker on their own node, just inside the framework's
    /// Move container. The actions are read by id: while the list animates,
    /// the Scrollable blocks them.
    Set<String?> moves(WidgetTester tester, String id) {
      final node = tester.getSemantics(find.byKey(ValueKey(id)));
      expect(node.getSemanticsData().identifier, isNotEmpty, reason: id);
      return {
        for (final action
            in node.parent!.getSemanticsData().customSemanticsActionIds ??
                const <int>[])
          CustomSemanticsAction.getAction(action)?.label,
      };
    }

    const upward = {'Move to the start', 'Move up'};

    void seed() {
      final ctl = controller();
      ctl.state = ctl.state.copyWith(
        entries: [
          for (var i = 0; i < 8; i++)
            TranslationEntry(id: 'card-$i', source: 'Card $i', order: i * 1e3),
          const TranslationEntry(id: 'blank'),
        ],
      );
    }

    testWidgets('after a wheel scroll', (tester) async {
      final semantics = tester.ensureSemantics();
      containerWith();
      seed();
      // Short enough that the cards scroll by more than one wheel step: the
      // list starts with them since Search moved to the top bar (owner,
      // 2026-11-22).
      await pump(tester, size: const Size(1200, 1700));
      final position = listPosition(tester);
      expect(position.maxScrollExtent, greaterThan(120));
      expect(moves(tester, 'blank'), isEmpty);
      expect(moves(tester, 'card-7'), upward);

      await wheel(tester, 120);
      await tester.pump();
      expect(position.pixels, 120);
      expect(moves(tester, 'blank'), isEmpty);
      expect(moves(tester, 'card-7'), upward);

      await wheel(tester, -60);
      await tester.pump();
      expect(moves(tester, 'blank'), isEmpty);
      expect(moves(tester, 'card-7'), upward);
      await unmount(tester);
      semantics.dispose();
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('while a file drag reveals the blank card', (tester) async {
      final semantics = tester.ensureSemantics();
      containerWith();
      seed();
      await pump(tester, size: const Size(1200, 1800));
      final position = listPosition(tester);
      final list = tester.getCenter(find.byType(ReorderableListView));
      Future<void> drag(String method) async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'desktop_drop',
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, [list.dx, list.dy]),
          ),
          (_) {},
        );
        await tester.pump();
      }

      await drag('entered');
      // Every frame of the reveal's scroll, and after it.
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(moves(tester, 'blank'), isEmpty, reason: 'frame $i');
        expect(moves(tester, 'card-7'), upward, reason: 'frame $i');
      }
      expect(position.pixels, greaterThan(0));
      expect(position.pixels, position.maxScrollExtent);
      await drag('exited');
      await unmount(tester);
      semantics.dispose();
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });
}
