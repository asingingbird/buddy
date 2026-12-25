import 'dart:async';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

final _en = AppLocalizationsEn();

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

/// The real controller, starting from [seed].
class _Seeded extends TranslateController {
  _Seeded(this.seed);
  final TranslateState seed;
  @override
  TranslateState build() {
    super.build();
    return seed;
  }
}

/// A model whose words the test sends; it answers once they end.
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

/// On-device OCR that is ready and never finishes a reading.
class _HeldOcr extends OcrService {
  _HeldOcr() : super(resolveModel: () async => null);
  @override
  Future<ModelReadinessState> readiness() async =>
      const ModelReadinessState.ready();
  @override
  Future<void> prewarm() async {}
  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) => Completer<OcrDocument>().future;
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

/// With Search open: the owner's TR-47.6 A (2026-11-27), a card being
/// translated stays listed whatever the query, with its Stop, and leaves
/// when the run ends only if its new text doesn't match, as the OCR tool's
/// cards do (TR-44.6 A); a run starts by clearing what Search matched, so a
/// card found by its translation left the list with its Stop. The owner's
/// note: the blue spinning circle in the card's translated pane goes, the
/// spinning Stop already shows the run. TR-47.7 A: a card edited so it no
/// longer matches stays listed while the focus is anywhere in it, its field
/// or its own buttons, so Tab reaches them; it left the list as Tab left its
/// field, the focus landing in Search's field.
void main() {
  late ProviderContainer container;
  late _StreamLlm llm;
  final png = Uint8List.fromList(
    image.encodePng(image.Image(width: 40, height: 40)),
  );

  Future<void> frames(WidgetTester tester, [int n = 6]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pump(WidgetTester tester, TranslateState seed) async {
    tester.view.physicalSize = const Size(1280, 800);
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
        translateControllerProvider.overrideWith(() => _Seeded(seed)),
        llmServiceProvider.overrideWithValue(llm),
        ocrServiceProvider.overrideWithValue(_HeldOcr()),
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
    await frames(tester, 5);
  }

  Future<void> searchFor(WidgetTester tester, String query) async {
    await tester.tap(find.byType(HistorySearchToggle));
    await frames(tester);
    await tester.enterText(
      find.descendant(
        of: find.byType(HistorySearchField),
        matching: find.byType(EditableText),
      ),
      query,
    );
    await frames(tester);
  }

  Finder card(String id) => find.byKey(ValueKey(('translate.card', id)));
  Finder inCard(String id, Finder what) =>
      find.descendant(of: card(id), matching: what);
  Finder noMatches() => find.text(_en.historyNoMatches);

  group('a text card found by its translation, translated again', () {
    const found = TranslationEntry(
      id: 'a',
      source: 'Where is the station?',
      translation: '车站在哪里？',
      phase: TranslatePhase.done,
      order: 10,
    );
    const state = TranslateState(
      entries: [
        found,
        TranslationEntry(id: 'blank'),
      ],
      imageEntries: [],
      target: TranslateLang.zh,
    );

    testWidgets('stays listed with its Stop while it is translated, with no '
        'spinner in its translation pane', (tester) async {
      await pump(tester, state);
      await searchFor(tester, '车站');
      expect(card('a'), findsOneWidget);
      await tester.tap(findTooltip(_en.navTranslate).first);
      await frames(tester);
      final entry = container.read(translateControllerProvider).entries.first;
      expect(entry.phase, TranslatePhase.working);
      // Kept until the run's first words (owner, 2026-11-28, TR-01 A).
      expect(entry.translation, '车站在哪里？');
      expect(card('a'), findsOneWidget);
      expect(inCard('a', find.byType(CircleStopButton)), findsOneWidget);
      expect(noMatches(), findsNothing);
      // The spinning Stop is the run's only sign.
      expect(inCard('a', find.byType(CircularProgressIndicator)), findsNothing);
      // Words that don't match yet: still listed while the run goes on.
      llm.words.add('你好');
      await frames(tester);
      expect(card('a'), findsOneWidget);
      await llm.words.close();
      await frames(tester);
    });

    testWidgets('leaves when the run ends if its new text does not match', (
      tester,
    ) async {
      await pump(tester, state);
      await searchFor(tester, '车站');
      await tester.tap(findTooltip(_en.navTranslate).first);
      await frames(tester);
      llm.words.add('你好');
      await llm.words.close();
      await frames(tester);
      expect(
        container.read(translateControllerProvider).entries.first.phase,
        TranslatePhase.done,
      );
      expect(card('a'), findsNothing);
      expect(noMatches(), findsOneWidget);
    });

    testWidgets('stays when the run ends if its new text matches', (
      tester,
    ) async {
      await pump(tester, state);
      await searchFor(tester, '车站');
      await tester.tap(findTooltip(_en.navTranslate).first);
      await frames(tester);
      llm.words.add('请问车站在哪里？');
      await llm.words.close();
      await frames(tester);
      expect(card('a'), findsOneWidget);
      expect(noMatches(), findsNothing);
    });
  });

  testWidgets('a picture found by its translation stays listed with its '
      'Stop while Retry reads it again', (tester) async {
    const picture = ImageEntry(
      id: 'img-1',
      attachmentId: 'att-1',
      phase: TranslatePhase.done,
      boxes: [
        OcrBox(
          box: [0.1, 0.1, 0.5, 0.2],
          sourceBoxes: [
            [0.1, 0.1, 0.5, 0.2],
          ],
          src: 'Exit',
          tgt: 'Salida',
          lineHeight: 0.2,
        ),
      ],
      obstacles: [
        [0.1, 0.1, 0.5, 0.2],
      ],
      resultText: 'Salida',
      translationLanguage: TranslateLang.es,
      order: 10,
    );
    await pump(
      tester,
      const TranslateState(
        entries: [TranslationEntry(id: 'blank')],
        imageEntries: [picture],
        target: TranslateLang.es,
      ),
    );
    await searchFor(tester, 'salida');
    expect(card('img-1'), findsOneWidget);
    await tester.tap(findTooltip(_en.actionRetry));
    await frames(tester);
    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .first;
    expect(entry.phase, TranslatePhase.working);
    expect(entry.boxes, isEmpty);
    expect(card('img-1'), findsOneWidget);
    expect(inCard('img-1', find.byType(CircleStopButton)), findsOneWidget);
    expect(noMatches(), findsNothing);
  });

  group('a found card edited so it no longer matches, then Tab', () {
    const edited = TranslationEntry(
      id: 'a',
      source: 'Where is the trian station?',
      translation: '火车站在哪里？',
      order: 10,
    );
    const other = TranslationEntry(
      id: 'b',
      source: 'Good morning',
      translation: '早上好',
      order: 11,
    );
    const state = TranslateState(
      entries: [
        edited,
        other,
        TranslationEntry(id: 'blank'),
      ],
      imageEntries: [],
      target: TranslateLang.zh,
    );

    Future<void> editFound(WidgetTester tester) async {
      await pump(tester, state);
      await searchFor(tester, 'trian');
      final field = find.byWidgetPredicate(
        (w) => w is TextField && w.controller?.text == edited.source,
      );
      await tester.tap(field);
      await frames(tester);
      await tester.enterText(field, 'Where is the train station?');
      await frames(tester);
      expect(card('a'), findsOneWidget);
    }

    bool focusInCard(String id) {
      final focus = FocusManager.instance.primaryFocus?.context;
      if (focus == null) return false;
      final elements = card(id).evaluate();
      if (elements.isEmpty) return false;
      final element = elements.single;
      var found = focus == element;
      focus.visitAncestorElements((a) {
        if (a == element) found = true;
        return !found;
      });
      return found;
    }

    testWidgets('keeps the card listed while the focus is on its own '
        'buttons', (tester) async {
      await editFound(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await frames(tester);
      expect(card('a'), findsOneWidget);
      expect(focusInCard('a'), isTrue);
      expect(noMatches(), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('filters it again once the focus has left the card', (
      tester,
    ) async {
      await editFound(tester);
      // Tab through the card's own controls until the focus leaves it.
      var tabs = 0;
      while (focusInCard('a') && tabs < 30) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await frames(tester, 2);
        tabs++;
      }
      await frames(tester);
      expect(tabs, greaterThan(1));
      expect(card('a'), findsNothing);
      expect(noMatches(), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });
}
