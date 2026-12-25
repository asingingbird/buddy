import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

final _en = AppLocalizationsEn();

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

/// Translate holding [entries]; dictation set by hand.
class _Cards extends TranslateController {
  _Cards(this.entries);
  final List<TranslationEntry> entries;

  @override
  TranslateState build() =>
      TranslateState(entries: entries, imageEntries: const []);

  /// Dictation starting on card [id]: it empties the card's source first.
  void dictate(String id) => state = state.copyWith(
    listening: true,
    listeningEntryId: id,
    entries: [
      for (final e in state.entries) e.id == id ? e.copyWith(source: '') : e,
    ],
  );

  void endDictation() =>
      state = state.copyWith(listening: false, clearListeningEntryId: true);

  @override
  void settleEmptiedCards() {}
}

/// TR-44.9 A and TR-44.10 A (owner, 2026-11-25): a card being edited or
/// dictated into stays listed under Search, and + stays enabled while
/// Search hides the blank card.
void main() {
  group('the screen under Search', () {
    late _Cards cards;
    late ProviderContainer container;

    Future<void> pump(
      WidgetTester tester,
      List<TranslationEntry> entries, {
      Size size = const Size(1280, 800),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      cards = _Cards(entries);
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          chatControllerProvider.overrideWith(_Chat.new),
          translateControllerProvider.overrideWith(() => cards),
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
      await tester.pumpAndSettle();
    }

    Finder search() => find.descendant(
      of: find.byType(HistorySearchField),
      matching: find.byType(EditableText),
    );

    Future<void> searchFor(WidgetTester tester, String query) async {
      await tester.tap(find.byType(HistorySearchToggle));
      await tester.pumpAndSettle();
      await tester.enterText(search(), query);
      await tester.pumpAndSettle();
    }

    Finder field(String text) => find.byWidgetPredicate(
      (w) => w is TextField && w.controller?.text == text,
    );

    String searchText(WidgetTester tester) =>
        tester.widget<EditableText>(search()).controller.text;

    const typo = TranslationEntry(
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

    testWidgets('TR-44.9: a card found and edited stays listed, its field '
        'focused, until the focus leaves it', (tester) async {
      await pump(tester, [typo, other, const TranslationEntry(id: 'blank')]);
      await searchFor(tester, 'trian');
      expect(field(typo.source), findsOneWidget);
      expect(field(other.source), findsNothing);

      await tester.tap(field(typo.source));
      await tester.pumpAndSettle();
      await tester.enterText(field(typo.source), 'Where is the train station?');
      await tester.pumpAndSettle();
      // Still listed, with the focus, though it no longer matches.
      final fixed = field('Where is the train station?');
      expect(fixed, findsOneWidget);
      expect(
        tester
            .widget<EditableText>(
              find.descendant(of: fixed, matching: find.byType(EditableText)),
            )
            .focusNode
            .hasFocus,
        isTrue,
      );
      expect(find.text(_en.historyNoMatches), findsNothing);
      // The next keys go to the card, not to Search.
      tester.testTextInput.enterText('Where is the train station?!');
      await tester.pumpAndSettle();
      expect(cards.state.entries.first.source, 'Where is the train station?!');
      expect(searchText(tester), 'trian');

      // The focus leaves: Search filters it again.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      expect(field('Where is the train station?!'), findsNothing);
      expect(find.text(_en.historyNoMatches), findsOneWidget);
    });

    testWidgets('TR-44.9: on a desktop, a press on the edited card\'s own '
        'button lands before the card is filtered again', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        await pump(tester, [typo, other, const TranslationEntry(id: 'blank')]);
        await searchFor(tester, 'trian');
        await tester.tap(field(typo.source));
        await tester.pumpAndSettle();
        await tester.enterText(field(typo.source), 'The train');
        await tester.pumpAndSettle();
        // The translation's Clear (✕), in the card's right-hand bar: a
        // press outside the field takes its focus on a desktop.
        final clears = findTooltip(_en.actionClear);
        expect(clears, findsNWidgets(2));
        // A person's press: frames go by between its down and its up.
        final press = await tester.startGesture(tester.getCenter(clears.last));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 50));
        expect(field('The train'), findsOneWidget, reason: 'still pressed');
        await press.up();
        await tester.pumpAndSettle();
        expect(cards.state.entries.first.translation, isEmpty);
        // Then, the focus gone, Search filters it again.
        expect(field('The train'), findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('TR-44.9: a card found and dictated into stays listed, with '
        'its dictation Stop, until dictation ends', (tester) async {
      await pump(tester, [typo, other, const TranslationEntry(id: 'blank')]);
      await searchFor(tester, 'station');
      expect(field(typo.source), findsOneWidget);
      cards.dictate('a');
      await tester.pumpAndSettle();
      // Its source emptied, the card stays, with dictation's Stop.
      expect(field(''), findsOneWidget);
      expect(findTooltip(_en.actionStop), findsWidgets);
      expect(find.text(_en.historyNoMatches), findsNothing);
      cards.endDictation();
      await tester.pumpAndSettle();
      expect(field(''), findsNothing);
      expect(find.text(_en.historyNoMatches), findsOneWidget);
    });

    testWidgets('TR-44.10: while Search hides the blank card, + is enabled; '
        'it closes Search and goes to the blank card, adding none', (
      tester,
    ) async {
      await pump(tester, [
        typo,
        other,
        const TranslationEntry(id: 'blank'),
      ], size: const Size(390, 844));
      await searchFor(tester, 'morning');
      expect(field(''), findsNothing, reason: 'Search hides the blank card');
      final add = find.descendant(
        of: find.byKey(const ValueKey('translate.add')),
        matching: find.byType(IconButton),
      );
      expect(tester.widget<IconButton>(add).onPressed, isNotNull);
      await tester.ensureVisible(add);
      await tester.pumpAndSettle();
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(find.byType(HistorySearchField), findsNothing);
      expect(cards.state.entries.where(isBlankCard), hasLength(1));
      expect(cards.state.entries.last.id, 'blank');
      expect(field(''), findsOneWidget);
      expect(tester.getRect(field('')).bottom, lessThanOrEqualTo(844));
      // With the blank card listed, + is greyed again.
      expect(tester.widget<IconButton>(add).onPressed, isNull);
    });
  });
}
