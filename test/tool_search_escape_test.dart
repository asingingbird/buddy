// XC-71 line 4: the top bar's Search closes with Escape in Translate,
// Scribe and the OCR tool, as in Chat, Draw, Call and the Workshop (their
// FindBar): closing it as Search again does, the search cleared and every
// card listed.
import 'package:buddy/data/db/database.dart' hide Agent;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Notes extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [
      ScribeEntry(id: 'one', title: 'Meeting notes', input: 'hello'),
      ScribeEntry(id: 'two', title: 'Shopping', input: 'bread'),
    ],
  );
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

class _Cards extends TranslateController {
  @override
  TranslateState build() => const TranslateState(
    entries: [
      TranslationEntry(
        id: 'a',
        source: 'Where is the station?',
        translation: '车站在哪里？',
        order: 10,
      ),
      TranslationEntry(
        id: 'b',
        source: 'Good morning',
        translation: '早上好',
        order: 11,
      ),
    ],
    imageEntries: [],
  );

  @override
  void settleEmptiedCards() {}
}

class _Readings extends OcrToolController {
  @override
  OcrToolState build() {
    final picture = Uint8List.fromList(
      image.encodePng(image.Image(width: 160, height: 30)),
    );
    OcrEntry read(String id, String line) => OcrEntry(
      id: id,
      imageBytes: picture,
      blocks: [
        [line],
      ],
      phase: OcrPhase.done,
    );
    return OcrToolState(
      entries: [read('a', 'Soup of the day'), read('b', 'Bread')],
    );
  }
}

Finder _field() => find.descendant(
  of: find.byType(HistorySearchField),
  matching: find.byType(EditableText),
);

/// Opens Search with the top bar's button, types [query], presses Escape.
Future<void> _searchThenEscape(WidgetTester tester, String query) async {
  await tester.tap(find.byType(HistorySearchToggle));
  await tester.pumpAndSettle();
  await tester.enterText(_field(), query);
  await tester.pumpAndSettle();
  expect(find.byType(HistorySearchField), findsOneWidget);
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pumpAndSettle();
}

/// [screen] over an in-memory database with [overrides], at 1280x800.
Future<void> _pump(
  WidgetTester tester,
  Widget screen,
  List<Override> overrides,
) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [appDatabaseProvider.overrideWithValue(db), ...overrides],
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.runAsync(db.close);
  });
  await tester.pumpWidget(l10nProviderHost(container, screen));
  await tester.pumpAndSettle();
}

bool _searchShownOpen(WidgetTester tester) =>
    tester.widget<HistorySearchToggle>(find.byType(HistorySearchToggle)).open;

void main() {
  testWidgets('Scribe: Escape closes Search and lists every note', (
    tester,
  ) async {
    await _pump(tester, const ScribeScreen(), [
      scribeControllerProvider.overrideWith(_Notes.new),
    ]);
    await _searchThenEscape(tester, 'meet');

    expect(find.byType(HistorySearchField), findsNothing);
    expect(_searchShownOpen(tester), isFalse);
    expect(find.text('Meeting notes'), findsOneWidget);
    expect(find.text('Shopping'), findsOneWidget);
    // Opened again, it starts empty, as after Search again.
    await tester.tap(find.byType(HistorySearchToggle));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(_field()).controller.text, isEmpty);
  });

  testWidgets('Translate: Escape closes Search and lists every card', (
    tester,
  ) async {
    await _pump(tester, const TranslateScreen(), [
      chatControllerProvider.overrideWith(_Chat.new),
      translateControllerProvider.overrideWith(_Cards.new),
      ocrReadinessProvider.overrideWithValue(
        const AsyncData(ModelReadinessState.ready()),
      ),
    ]);
    Finder card(String text) => find.byWidgetPredicate(
      (w) => w is TextField && w.controller?.text == text,
    );
    await _searchThenEscape(tester, 'station');

    expect(find.byType(HistorySearchField), findsNothing);
    expect(_searchShownOpen(tester), isFalse);
    expect(card('Where is the station?'), findsOneWidget);
    expect(card('Good morning'), findsOneWidget);
    await tester.tap(find.byType(HistorySearchToggle));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(_field()).controller.text, isEmpty);
  });

  testWidgets('OCR: Escape closes Search and lists every reading', (
    tester,
  ) async {
    await _pump(tester, const OcrScreen(), [
      ocrToolControllerProvider.overrideWith(_Readings.new),
      ocrServiceProvider.overrideWithValue(
        OcrService(resolveModel: () async => null),
      ),
      ocrReadinessProvider.overrideWithValue(
        const AsyncData(ModelReadinessState.ready()),
      ),
    ]);
    Finder card(String id) => find.byKey(ValueKey('ocr-card-$id'));
    await _searchThenEscape(tester, 'soup');

    expect(find.byType(HistorySearchField), findsNothing);
    expect(_searchShownOpen(tester), isFalse);
    expect(card('a'), findsOneWidget);
    expect(card('b'), findsOneWidget);
    await tester.tap(find.byType(HistorySearchToggle));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(_field()).controller.text, isEmpty);
  });
}
