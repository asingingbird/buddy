// TR-27 lines 6-8 and TR-28 line 4: where a screen reader's focus goes in
// Translate's list after a Move and after Scroll to bottom, which controls
// it may land on, and the name each placed card's Move node reads.
import 'dart:io' show sleep;

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' hide Agent;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_card_bars.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/following_list_view.dart'
    show ScrollToBottomButton;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Translate extends TranslateController {
  @override
  TranslateState build() => const TranslateState(imageEntries: []);
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

/// Whether each frame stalls for 1.1 s of wall-clock time (a busy machine or
/// a slow phone), while no frame time passes.
bool Function() _stallFrames = () => false;
var _stallRegistered = false;

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late AppLocalizations en;

  setUpAll(() async {
    en = await AppLocalizations.delegate.load(const Locale('en'));
  });

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(AttachmentStore(db)),
        translateControllerProvider.overrideWith(_Translate.new),
        chatControllerProvider.overrideWith(_Chat.new),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        ocrServiceProvider.overrideWithValue(
          OcrService(resolveModel: () async => null),
        ),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  TranslateController controller() =>
      container.read(translateControllerProvider.notifier);

  /// [count] translated text cards, oldest first, and the blank card.
  void seed(int count) {
    final ctl = controller();
    ctl.state = ctl.state.copyWith(
      entries: [
        for (var i = 0; i < count; i++)
          TranslationEntry(
            id: 'card-$i',
            source: 'Card $i',
            translation: '卡片 $i',
            order: i * 1e3,
          ),
        const TranslationEntry(id: 'blank'),
      ],
    );
  }

  List<String> order() => [
    for (final entry
        in controller().state.entries.toList()
          ..sort((a, b) => cardOrderOf(a).compareTo(cardOrderOf(b))))
      entry.id,
  ];

  /// Translate at [size] with a screen reader on (TalkBack sets
  /// accessibleNavigation; Switch Access and Voice Access, off with
  /// [reader] false, use the same actions without it), recording the focus
  /// events it would be sent.
  Future<List<int>> pump(
    WidgetTester tester,
    Size size, {
    bool reader = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (reader) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
    }
    final focused = <int>[];
    tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<Object?>(
      SystemChannels.accessibility,
      (message) async {
        if (message case {'type': 'focus', 'nodeId': final int id}) {
          focused.add(id);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger
          .setMockDecodedMessageHandler<Object?>(
            SystemChannels.accessibility,
            null,
          ),
    );
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await tester.pump();
    return focused;
  }

  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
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

  /// The framework's Move container around card [id]: the card's own node
  /// when its rule marker merged into it, else the node around it.
  SemanticsNode movesNode(WidgetTester tester, String id) {
    final node = tester.getSemantics(find.byKey(ValueKey(id)));
    return node.getSemanticsData().customSemanticsActionIds?.isNotEmpty == true
        ? node
        : node.parent!;
  }

  /// What a screen reader reads for a card's Move node [moves]: its own
  /// label, or that of the card's node just inside it, which covers it
  /// whole, so it shows whenever any of the card does.
  String movesName(SemanticsNode moves) {
    if (moves.label.isNotEmpty) return moves.label;
    var name = '';
    moves.visitChildren((child) {
      if (child.rect.size == moves.rect.size) {
        name = child.label;
      }
      return name.isEmpty;
    });
    return name;
  }

  /// [node]'s rect in the window.
  Rect globalRect(SemanticsNode node) {
    var rect = node.rect;
    for (SemanticsNode? n = node; n != null; n = n.parent) {
      if (n.transform != null) {
        rect = MatrixUtils.transformRect(n.transform!, rect);
      }
    }
    return rect;
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  group("AndChk19Call4 P2: after a Move, a screen reader's focus stays on the "
      'moved card', () {
    for (final (label, from, to) in const [
      ('Move up', 'card-5', 4),
      ('Move down', 'card-5', 6),
      ('Move to the start', 'card-10', 0),
      ('Move to the end', 'card-1', 11),
    ]) {
      // REG-247 line 29: it lapsed after a second on the clock, so a frame
      // that late lost it.
      for (final stalled in const [false, true]) {
        testWidgets(
          '$label ($from)${stalled ? ', 1.1 s passing before the frames' : ''}',
          (tester) async {
            final semantics = tester.ensureSemantics();
            seed(12);
            final focused = await pump(tester, const Size(390, 844));
            final position = listPosition(tester);
            // Bring the card to the middle of the list's view.
            final card = find.byKey(ValueKey(from));
            while (card.evaluate().isEmpty) {
              position.jumpTo(position.pixels + 200);
              await tester.pump();
            }
            position.jumpTo(
              position.pixels +
                  tester.getCenter(card).dy -
                  tester.getCenter(find.byType(ReorderableListView)).dy,
            );
            await tester.pump();
            final before = movesNode(tester, from);

            tester.semantics.customAction(
              find.semantics.byPredicate((node) => node.id == before.id),
              CustomSemanticsAction(label: label),
            );
            if (stalled) sleep(const Duration(milliseconds: 1100));
            await frames(tester);
            expect(order().indexOf(from), to);
            final after = movesNode(tester, from);
            expect(focused, [after.id]);
            expect(movesName(after), en.translateDragToReorder);
            // It is in view.
            final list = tester.getRect(find.byType(ReorderableListView));
            final shown = tester.getRect(card).intersect(list);
            expect(shown.height, greaterThan(100));
            await unmount(tester);
            semantics.dispose();
          },
        );
      }
    }
  });

  // REG-247 line 32: a Move beside a card taller than what the list builds
  // around the view jumped the list to its end, the moved card nowhere in
  // view.
  group('after a Move beside a very tall card the moved card is in view', () {
    const paragraph =
        'A long article pasted in to translate, sentence after sentence, so '
        'that its card is far taller than the window. ';
    for (final reader in const [true, false]) {
      for (final (label, moved, to) in const [
        ('Move up', 'card-2', 1),
        ('Move down', 'card-0', 1),
      ]) {
        testWidgets('$label ($moved), screen reader '
            '${reader ? 'on' : 'off'}', (tester) async {
          final semantics = tester.ensureSemantics();
          final ctl = controller();
          ctl.state = ctl.state.copyWith(
            entries: [
              for (var i = 0; i < 10; i++)
                TranslationEntry(
                  id: 'card-$i',
                  source: i == 1 ? paragraph * 60 : 'Card $i',
                  translation: i == 1 ? '很长的文章。' * 400 : '卡片 $i',
                  order: i * 1e3,
                ),
              const TranslationEntry(id: 'blank'),
            ],
          );
          final focused = await pump(
            tester,
            const Size(390, 844),
            reader: reader,
          );
          final position = listPosition(tester);
          final card = find.byKey(ValueKey(moved));
          while (card.evaluate().isEmpty) {
            position.jumpTo(position.pixels + 300);
            await tester.pump();
          }
          final list = tester.getRect(find.byType(ReorderableListView));
          // The moved card's top 20 px under the list's top.
          position.jumpTo(
            position.pixels + tester.getRect(card).top - list.top - 20,
          );
          await tester.pump();
          final tall = tester.getRect(
            find.byKey(const ValueKey('card-1'), skipOffstage: false),
          );
          expect(tall.height, greaterThan(9000));
          final before = movesNode(tester, moved);

          tester.semantics.customAction(
            find.semantics.byPredicate((node) => node.id == before.id),
            CustomSemanticsAction(label: label),
          );
          await frames(tester);
          expect(order().indexOf(moved), to);
          expect(
            card,
            findsOneWidget,
            reason:
                'the list at ${position.pixels} of '
                '${position.maxScrollExtent}',
          );
          final shown = tester.getRect(card).intersect(list);
          expect(shown.height, greaterThan(100));
          if (reader) expect(focused, [movesNode(tester, moved).id]);
          await unmount(tester);
          semantics.dispose();
        });
      }
    }
  });

  group('AndChk19Call4 P4: Scroll to bottom', () {
    // REG-247 line 29: the focus on arrival lapsed after a second on the
    // clock, so frames that slow left it where TalkBack put it.
    for (final stalled in const [false, true]) {
      testWidgets(
        "is named for Translate, and as it arrives a screen reader's focus "
        "goes to the blank card's field"
        "${stalled ? ', 1.1 s passing in each frame' : ''}",
        (tester) async {
          final semantics = tester.ensureSemantics();
          seed(12);
          final focused = await pump(tester, const Size(390, 844));
          final arrow = find.byType(ScrollToBottomButton);
          expect(arrow, findsOneWidget);
          expect(find.bySemanticsLabel(en.translateScrollToBottom), findsOne);
          expect(
            find.bySemanticsLabel(en.conversationScrollToBottom),
            findsNothing,
          );

          if (stalled) {
            if (!_stallRegistered) {
              _stallRegistered = true;
              tester.binding.addPersistentFrameCallback((_) {
                if (_stallFrames()) sleep(const Duration(milliseconds: 1100));
              });
            }
            // Until the focus moves.
            _stallFrames = () => focused.isEmpty;
            addTearDown(() => _stallFrames = () => false);
          }
          await tester.tap(arrow);
          await frames(tester);
          _stallFrames = () => false;
          expect(listPosition(tester).extentAfter, lessThan(1));
          final field = tester.getSemantics(
            find.descendant(
              of: find.byKey(const ValueKey('blank')),
              matching: find.byElementPredicate(
                (element) => element.renderObject is RenderEditable,
              ),
            ),
          );
          expect(field.flagsCollection.isTextField, isTrue);
          expect(focused, [field.id]);
          // The keyboard stays down: only the screen reader's focus moved.
          expect(
            tester.testTextInput.isVisible,
            isFalse,
            reason: 'the field took input focus',
          );
          await unmount(tester);
          semantics.dispose();
        },
      );
    }

    testWidgets(
      "a card's control mostly scrolled out of the list's view is not a "
      'screen-reader stop; one mostly in view is',
      (tester) async {
        final semantics = tester.ensureSemantics();
        seed(12);
        await pump(tester, const Size(390, 844));
        final position = listPosition(tester);
        final card = find.byKey(const ValueKey('card-4'));
        while (card.evaluate().isEmpty) {
          position.jumpTo(position.pixels + 200);
          await tester.pump();
        }
        final delete = find.descendant(
          of: card,
          matching: find.byType(TranslateDeleteButton),
        );
        final list = tester.getRect(find.byType(ReorderableListView));
        // Whether a screen reader has a Delete stop over [target].
        bool isStop(Rect target) => find.semantics
            .byPredicate(
              (node) =>
                  node.tooltip == en.actionDelete &&
                  globalRect(node).overlaps(target),
            )
            .evaluate()
            .isNotEmpty;

        // Its 48 px target shows 10 px under the list's top edge, then 30.
        for (final (showing, stop) in const [(10.0, false), (30.0, true)]) {
          final target = tester.getRect(
            find.descendant(of: delete, matching: find.byType(IconButton)),
          );
          position.jumpTo(
            position.pixels + target.bottom - (list.top + showing),
          );
          // The controls check where they are after the frame that moved
          // them, and the semantics follow in the next.
          await tester.pump();
          await tester.pump();
          final shownTarget = tester.getRect(
            find.descendant(of: delete, matching: find.byType(IconButton)),
          );
          expect(
            isStop(shownTarget),
            stop,
            reason: '$showing px of ${target.height} px in view',
          );
        }
        await unmount(tester);
        semantics.dispose();
      },
    );
  });

  testWidgets(
    "AndChk19Call4 P3: a placed card's Move node has its own name while its "
    'handle is out of view, as the next card coming in at the foot is',
    (tester) async {
      final semantics = tester.ensureSemantics();
      seed(12);
      await pump(tester, const Size(390, 844));
      final list = tester.getRect(find.byType(ReorderableListView));
      // Card 3's top 60 px show at the list's foot; its handle is below.
      final position = listPosition(tester);
      final card = find.byKey(const ValueKey('card-3'));
      while (card.evaluate().isEmpty) {
        position.jumpTo(position.pixels + 200);
        await tester.pump();
      }
      position.jumpTo(
        position.pixels + tester.getRect(card).top - (list.bottom - 60),
      );
      await tester.pump();
      final handle = tester.getRect(
        find.descendant(of: card, matching: find.byType(TranslateDragHandle)),
      );
      expect(handle.top, greaterThan(list.bottom));
      final node = movesNode(tester, 'card-3');
      expect(movesName(node), en.translateDragToReorder);
      expect(node.getSemanticsData().customSemanticsActionIds, isNotEmpty);
      await unmount(tester);
      semantics.dispose();
    },
  );

  testWidgets(
    "AndChk19Call4 follow-up: a placed card's \"Drag to reorder\" stop takes "
    "a screen reader's double-tap itself, and it changes nothing",
    (tester) async {
      final semantics = tester.ensureSemantics();
      seed(3);
      await pump(tester, const Size(390, 844));
      final state = controller().state;
      for (final id in ['card-0', 'card-1', 'card-2']) {
        final moves = movesNode(tester, id);
        // The node TalkBack stops on: the Move node, or the card's named
        // node just inside it.
        var stop = moves;
        if (moves.label.isEmpty) {
          moves.visitChildren((child) {
            if (child.label == en.translateDragToReorder) stop = child;
            return identical(stop, moves);
          });
        }
        expect(stop.label, en.translateDragToReorder, reason: id);
        // Without a tap of its own, Android delivers a double-tap as a tap
        // on the node's centre, which is one of the card's controls.
        expect(
          stop.getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
          reason: id,
        );
        tester.semantics.tap(
          find.semantics.byPredicate((node) => node.id == stop.id),
        );
        await frames(tester);
        expect(identical(controller().state, state), isTrue, reason: id);
        expect(controller().state.listening, isFalse, reason: id);
        expect(tester.testTextInput.isVisible, isFalse, reason: id);
      }
      await unmount(tester);
      semantics.dispose();
    },
  );
}
