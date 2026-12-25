import 'dart:async';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_card_bars.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_card.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' as widgets;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// TR-47 line 9: a key typed or a word streamed into one Translate card
/// built every built card again, picture cards too, and the language bar,
/// which measured all its language names again. Only the card that changed
/// is built now; what the cards show is as before.

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

/// The real controller, starting from [_seed]; [set] stands in for a
/// change made elsewhere.
class _Seeded extends TranslateController {
  @override
  TranslateState build() {
    super.build();
    return _seed;
  }

  void set(TranslateState next) => state = next;
}

/// A model whose words the test sends, one delta at a time.
class _StreamLlm implements LlmService {
  final words = StreamController<String>();
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    await for (final w in words.stream) {
      yield TextDelta(w);
    }
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Store extends AttachmentStore {
  _Store(super.db, this.bytes);
  final Uint8List bytes;
  @override
  Future<Uint8List?> bytesOf(String id) => SynchronousFuture(bytes);
  @override
  Future<ImageSize?> dimensionsOf(String id) =>
      SynchronousFuture(const ImageSize(40, 40));
  @override
  Future<void> incRef(String id) => SynchronousFuture(null);
  @override
  Future<void> decRef(String id) => SynchronousFuture(null);
}

/// Three text cards (the blank one among them) and two pictures, all built.
const _seed = TranslateState(
  entries: [
    TranslationEntry(id: 'a', source: 'Good', order: 10),
    TranslationEntry(id: 'c', source: 'Thanks', translation: '谢谢', order: 7),
    TranslationEntry(id: 'blank'),
  ],
  imageEntries: [
    ImageEntry(
      id: 'img-1',
      attachmentId: 'att-1',
      phase: TranslatePhase.done,
      order: 8,
      boxes: [
        OcrBox(box: [0.1, 0.1, 0.5, 0.2], src: 'Exit', tgt: '出口'),
      ],
      resultText: '出口',
    ),
    ImageEntry(
      id: 'img-2',
      attachmentId: 'att-2',
      phase: TranslatePhase.done,
      order: 9,
      boxes: [
        OcrBox(box: [0.1, 0.1, 0.5, 0.2], src: 'Push', tgt: '推'),
      ],
      resultText: '推',
    ),
  ],
  target: TranslateLang.zh,
);

/// Builds per widget kind, counted while [counting].
class _Builds {
  int bar = 0;
  int textCards = 0;
  int pictureCards = 0;
  bool counting = false;

  void reset() => bar = textCards = pictureCards = 0;
}

void main() {
  late ProviderContainer container;
  late _StreamLlm llm;
  late _Builds builds;
  final png = Uint8List.fromList(
    image.encodePng(image.Image(width: 40, height: 40)),
  );

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    llm = _StreamLlm();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Store(db, png)),
        chatControllerProvider.overrideWith(_Chat.new),
        translateModelRefProvider.overrideWith(_Model.new),
        translateControllerProvider.overrideWith(_Seeded.new),
        llmServiceProvider.overrideWithValue(llm),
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
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    builds = _Builds();
    final old = widgets.debugOnRebuildDirtyWidget;
    widgets.debugOnRebuildDirtyWidget = (element, builtOnce) {
      old?.call(element, builtOnce);
      if (!builds.counting) return;
      final widget = element.widget;
      if (widget is TranslateImageCard) builds.pictureCards++;
      switch (widget.runtimeType.toString()) {
        case '_LanguageBar':
          builds.bar++;
        case '_TextTranslationCard':
          builds.textCards++;
      }
    };
    addTearDown(() => widgets.debugOnRebuildDirtyWidget = old);
  }

  Finder field(String text) => find.byWidgetPredicate(
    (w) => w is TextField && w.controller?.text == text,
  );

  testWidgets('a key typed into one card builds that card alone: not the '
      'other cards, the pictures or the language bar', (tester) async {
    await pump(tester);
    expect(find.byType(TranslateImageCard), findsNWidgets(2));
    await tester.tap(field('Good'));
    await tester.pump();

    builds.counting = true;
    var text = 'Good';
    for (final c in ' morning'.split('')) {
      await tester.enterText(field(text), text += c);
      await tester.pump();
    }
    expect(
      container.read(translateControllerProvider).entries.first.source,
      'Good morning',
    );
    expect(field('Good morning'), findsOneWidget);
    expect(builds.textCards, 8, reason: 'once a key, the card typed into');
    expect(builds.pictureCards, 0);
    expect(builds.bar, 0);
  });

  testWidgets('a word streamed into one card builds that card alone', (
    tester,
  ) async {
    await pump(tester);
    var changes = 0;
    final sub = container.listen(
      translateControllerProvider,
      (_, _) => changes++,
    );
    addTearDown(sub.close);

    builds.counting = true;
    final run = container
        .read(translateControllerProvider.notifier)
        .translate('a');
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      llm.words.add('早');
      await tester.pump();
    }
    await llm.words.close();
    await tester.pump();
    await run;
    await tester.pump();
    expect(
      container.read(translateControllerProvider).entries.first.translation,
      '早' * 20,
    );
    expect(find.text('早' * 20), findsOneWidget);
    expect(builds.textCards, greaterThan(0));
    expect(
      builds.textCards,
      lessThanOrEqualTo(changes),
      reason: 'at most once a change, the card streamed into',
    );
    expect(builds.pictureCards, 0);
    expect(builds.bar, 0);
  });

  testWidgets('a card is still built for its own changes: a language, '
      'dictation and its place under Search', (tester) async {
    await pump(tester);
    builds.counting = true;

    // Another target language: the bar and each text card's Read follow.
    container
        .read(translateControllerProvider.notifier)
        .setTarget(TranslateLang.ja);
    await tester.pump();
    expect(builds.bar, greaterThan(0));
    expect(builds.textCards, greaterThan(0));

    // Dictation into card a, its text unchanged: its Stop shows.
    expect(find.byType(CircleStopButton), findsNothing);
    final ctl = container.read(translateControllerProvider.notifier) as _Seeded;
    ctl.set(
      container
          .read(translateControllerProvider)
          .copyWith(listening: true, listeningEntryId: 'a'),
    );
    await tester.pump();
    expect(find.byType(CircleStopButton), findsOneWidget);
    ctl.set(
      container
          .read(translateControllerProvider)
          .copyWith(listening: false, clearListeningEntryId: true),
    );
    await tester.pump();
    expect(find.byType(CircleStopButton), findsNothing);

    // Search lists card a alone: its handle moves it from the top.
    int handleOf(String text) => tester
        .widget<TranslateDragHandle>(
          find.descendant(
            of: find.ancestor(
              of: field(text),
              matching: find.byWidgetPredicate(
                (w) => w.runtimeType.toString() == '_TextTranslationCard',
              ),
            ),
            matching: find.byType(TranslateDragHandle),
          ),
        )
        .index;
    expect(handleOf('Good'), 3);
    await tester.tap(find.byType(HistorySearchToggle));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(
      find.descendant(
        of: find.byType(HistorySearchField),
        matching: find.byType(EditableText),
      ),
      'good',
    );
    await tester.pump();
    expect(find.byType(TranslateImageCard), findsNothing);
    expect(handleOf('Good'), 0);
  });
}
