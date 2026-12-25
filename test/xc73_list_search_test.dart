import 'dart:typed_data';

import 'package:buddy/core/list_search.dart';
import 'package:buddy/data/db/database.dart' hide CallTurn;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_turn.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/list_search.dart';

/// XC-73.6 A (owner, 2026-11-30): every list with a Search field finds an
/// item when every word typed is in it, in any order, ignoring case and
/// Latin accents ("cafe" finds "Café"), through one matcher
/// ([ListSearch]), as Chat's History already takes the words in any order.
/// Before, Draw's and Call's History, Translate's, Scribe's and OCR's cards
/// and Saved words needed the words together as typed, so "red apple" found
/// nothing in "The apple is red". Chinese, typed without spaces, is one
/// word, found as typed. The libraries and pickers are in
/// xc73_library_search_test.dart.
void main() {
  group('ListSearch', () {
    bool finds(String query, List<String> fields) =>
        ListSearch(query).matches(fields);

    test('every word, in any order, each in any field', () {
      expect(finds('red apple', ['The apple is red']), isTrue);
      expect(finds('apple red', ['The apple is red']), isTrue);
      expect(finds('red apple', ['The apple', 'is red']), isTrue);
      expect(finds('red apple', ['The apple is green']), isFalse);
      expect(finds('red apple', ['The apple', 'is green']), isFalse);
      expect(finds('red apple', []), isFalse);
      // Each word on its own: one inside another still counts.
      expect(finds('app apple', ['apple']), isTrue);
    });

    test('case and Latin accents are ignored, on both sides', () {
      expect(finds('cafe', ['Café au lait']), isTrue);
      expect(finds('CAFÉ', ['cafe au lait']), isTrue);
      expect(finds('creme brulee', ['Crème brûlée']), isTrue);
      expect(finds('strasse', ['Straße']), isTrue);
      expect(finds("pa'anga", ['Tongan paʻanga']), isTrue);
      expect(finds('cafe', ['Coffee']), isFalse);
    });

    test('Chinese typed without spaces is one word, found as typed', () {
      expect(finds('车站', ['火车站在哪里？']), isTrue);
      expect(finds('火车站在哪里', ['火车站在哪里？']), isTrue);
      expect(finds('站车', ['火车站在哪里？']), isFalse);
      // Spaced, its words are found in any order.
      expect(finds('哪里 火车', ['火车站在哪里？']), isTrue);
      expect(finds('哪里　火车', ['火车站在哪里？']), isTrue);
      expect(finds('哪里 天气', ['火车站在哪里？']), isFalse);
    });

    test('only spaces typed find everything', () {
      for (final query in ['', ' ', '  \t\n', '　']) {
        final search = ListSearch(query);
        expect(search.isEmpty, isTrue, reason: '"$query"');
        expect(search.matches(const []), isTrue, reason: '"$query"');
      }
      expect(ListSearch(' red ').isEmpty, isFalse);
    });

    test('fields are read only until every word is found', () {
      Iterable<String> fields() sync* {
        yield 'The apple';
        yield 'is red';
        throw StateError('read past the last word found');
      }

      expect(ListSearch('red apple').matches(fields()), isTrue);
    });
  });

  group('the History lists', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    test("Call's History finds a call by every word, in its title or any "
        'turn, in any order', () async {
      final repo = CallRepo(db);
      await repo.saveSession(
        sessionId: 'fruit',
        language: 'en',
        turns: const [
          CallTurn(id: 'u1', role: Role.user, text: 'The apple is red.'),
          CallTurn(id: 'a1', role: Role.assistant, text: 'A nice colour.'),
        ],
      );
      await repo.setTitle('fruit', 'Café visit');
      await repo.saveSession(
        sessionId: 'other',
        language: 'en',
        turns: const [
          CallTurn(id: 'u2', role: Role.user, text: 'The pear is green.'),
        ],
      );
      await repo.setTitle('other', 'Market');
      Future<List<String>> found(String query) async => [
        for (final call in await repo.searchSessions(query)) call.id,
      ];

      expect(await found('red apple'), ['fruit']);
      expect(await found('cafe'), ['fruit']);
      // One word in the title, the others in two turns.
      expect(await found('nice CAFE red'), ['fruit']);
      expect(await found('red pear'), isEmpty);
      expect(await found('the is'), unorderedEquals(['fruit', 'other']));
      expect(await found('  '), hasLength(2));
    });

    test("Chat's History keeps its index, which already takes the words in "
        'any order', () async {
      await db
          .into(db.sessions)
          .insert(
            SessionsCompanion.insert(
              id: 'chat',
              title: const Value('Fruit'),
              createdAt: 1,
              updatedAt: 1,
            ),
          );
      await db
          .into(db.messages)
          .insert(
            MessagesCompanion.insert(
              id: 'm',
              sessionId: 'chat',
              role: 'user',
              parts: '[{"t":"text","text":"The apple is red"}]',
              createdAt: 1,
            ),
          );
      final found = await SessionRepo(db).searchSessions('red apple');
      expect(found.map((s) => s.id), ['chat']);
    });

    testWidgets("Draw's History finds a session by every word, in its "
        'title or any prompt', (tester) async {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          drawControllerProvider.overrideWith(_Draw.new),
        ],
      );
      final history = ProviderContainer(
        parent: container,
        overrides: [drawHistoryProvider.overrideWith(_DrawHistory.new)],
      );
      addTearDown(() {
        history.dispose();
        container.dispose();
      });
      await tester.pumpWidget(
        l10nProviderHost(history, const Scaffold(body: DrawHistoryDrawer())),
      );
      await tester.pumpAndSettle();
      Future<List<String>> shown(String query) async {
        await tester.enterText(find.byType(TextField), query);
        await tester.pumpAndSettle();
        return [
          for (final title in ['Café sketch', 'Market'])
            if (find.text(title).evaluate().isNotEmpty) title,
        ];
      }

      expect(await shown('red apple'), ['Café sketch']);
      expect(await shown('cafe'), ['Café sketch']);
      expect(await shown('sketch BLUE red'), ['Café sketch']);
      expect(await shown('red pear'), isEmpty);
      expect(find.text('No matches'), findsOneWidget);
      expect(await shown(''), ['Café sketch', 'Market']);
    });
  });

  group('the card lists', () {
    late AppDatabase db;
    late ProviderContainer container;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          translateControllerProvider.overrideWith(_Translate.new),
          scribeControllerProvider.overrideWith(_Scribe.new),
          ocrToolControllerProvider.overrideWith(_Ocr.new),
          ocrServiceProvider.overrideWithValue(
            OcrService(resolveModel: () async => null),
          ),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.ready()),
          ),
        ],
      );
    });
    tearDown(() async {
      container.dispose();
      await db.close();
    });

    /// Frames enough for pictures and the store to load, without waiting
    /// on a ring that never stops (as tr44_ocr_search_test's).
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    /// [screen] in a tall window, with its Search open.
    Future<void> pump(WidgetTester tester, Widget screen) async {
      tester.view.physicalSize = const Size(1280, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(l10nProviderHost(container, screen));
      await settle(tester);
      await openListSearch(tester);
      await settle(tester);
    }

    /// The cards of [ids] listed after typing [query] in Search.
    Future<List<String>> shown(
      WidgetTester tester,
      String query,
      List<String> ids, {
      String Function(String id)? key,
    }) async {
      await tester.enterText(
        find.descendant(
          of: find.byType(HistorySearchField),
          matching: find.byType(EditableText),
        ),
        query,
      );
      await settle(tester);
      return [
        for (final id in ids)
          if (find.byKey(ValueKey(key?.call(id) ?? id)).evaluate().isNotEmpty)
            id,
      ];
    }

    testWidgets("Translate's text and picture cards", (tester) async {
      await pump(tester, const TranslateScreen());
      const ids = ['fruit', 'weather', 'menu', 'sign'];
      Future<List<String>> found(String query) => shown(tester, query, ids);

      expect(await found('red apple'), ['fruit']);
      expect(await found('cafe'), ['menu']);
      // Words in a picture's two text boxes and its translation.
      expect(await found('tickets cafe 门票'), ['menu']);
      expect(await found('天气'), ['weather']);
      expect(await found('气天'), isEmpty);
      expect(await found('red pear'), isEmpty);
      expect(find.text(_en.historyNoMatches), findsOneWidget);
    });

    testWidgets("Scribe's notes, by title, text or shown result", (
      tester,
    ) async {
      await pump(tester, const ScribeScreen());
      const ids = ['fruit', 'other'];
      Future<List<String>> found(String query) => shown(tester, query, ids);

      expect(await found('red apple'), ['fruit']);
      expect(await found('cafe'), ['fruit']);
      // The title's word, the text's and the result's.
      expect(await found('minutes cafe red'), ['fruit']);
      expect(await found('red pear'), isEmpty);
      expect(find.text(_en.historyNoMatches), findsOneWidget);
    });

    testWidgets("OCR's cards, by the text read", (tester) async {
      await pump(tester, const OcrScreen());
      const ids = ['fruit', 'other'];
      Future<List<String>> found(String query) =>
          shown(tester, query, ids, key: (id) => 'ocr-card-$id');

      expect(await found('red apple'), ['fruit']);
      expect(await found('CAFE'), ['fruit']);
      expect(await found('red pear'), isEmpty);
      expect(find.text(_en.historyNoMatches), findsOneWidget);
    });

    testWidgets('Saved words', (tester) async {
      final repo = container.read(savedWordsRepoProvider);
      await tester.runAsync(() async {
        await repo.add('apple pie', 'en2zh');
        await repo.add('café au lait', 'en2zh');
        await repo.add('pear', 'en2zh');
      });
      await tester.pumpWidget(
        l10nProviderHost(container, const SavedWordsScreen()),
      );
      await settle(tester);
      await openListSearch(tester);
      await settle(tester);
      Future<List<String>> found(String query) async {
        await tester.enterText(find.byType(TextField).first, query);
        await settle(tester);
        return [
          for (final word in ['apple pie', 'café au lait', 'pear'])
            if (find.text(word).evaluate().isNotEmpty) word,
        ];
      }

      expect(await found('pie apple'), ['apple pie']);
      expect(await found('LAIT cafe'), ['café au lait']);
      expect(await found('pie pear'), isEmpty);
      expect(find.text(_en.historyNoMatches), findsOneWidget);
    });
  });
}

final _en = lookupAppLocalizations(const Locale('en'));

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState();
}

class _DrawHistory extends DrawHistoryController {
  @override
  Future<List<DrawSessionEntry>> build() async => const [
    DrawSessionEntry(
      sessionId: 'fruit',
      title: 'Café sketch',
      prompts: ['The apple is red', 'Make the sky blue'],
      imageCount: 2,
      updatedAt: 2,
      thumbnailId: '',
    ),
    DrawSessionEntry(
      sessionId: 'other',
      title: 'Market',
      prompts: ['A green pear'],
      imageCount: 1,
      updatedAt: 1,
      thumbnailId: '',
    ),
  ];
}

class _Translate extends TranslateController {
  @override
  TranslateState build() => const TranslateState(
    entries: [
      TranslationEntry(id: 'fruit', source: 'The apple is red', order: 1),
      TranslationEntry(
        id: 'weather',
        source: 'Nice weather',
        translation: '天气很好',
        order: 2,
      ),
    ],
    imageEntries: [
      ImageEntry(
        id: 'menu',
        attachmentId: 'missing-menu',
        boxes: [
          OcrBox(box: [0.1, 0.1, 0.5, 0.2], src: 'Café', tgt: '早上好'),
          OcrBox(
            box: [0.1, 0.3, 0.5, 0.4],
            src: 'Museum tickets',
            tgt: '博物馆门票',
          ),
        ],
        resultText: '早上好\n博物馆门票',
      ),
      ImageEntry(
        id: 'sign',
        attachmentId: 'missing-sign',
        boxes: [
          OcrBox(box: [0.1, 0.1, 0.5, 0.2], src: 'Pear', tgt: '梨'),
        ],
        resultText: '梨',
      ),
    ],
  );
}

class _Scribe extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [
      ScribeEntry(
        id: 'fruit',
        title: 'Café',
        titleEdited: true,
        input: 'The apple is red.',
        output: 'Meeting minutes: the apple is red.',
        mode: ScribeMode.format,
        phase: ScribePhase.done,
      ),
      ScribeEntry(
        id: 'other',
        title: 'Market',
        titleEdited: true,
        input: 'A green pear.',
      ),
    ],
  );
}

Uint8List _png() =>
    Uint8List.fromList(image.encodePng(image.Image(width: 160, height: 30)));

class _Ocr extends OcrToolController {
  @override
  OcrToolState build() {
    final picture = _png();
    return OcrToolState(
      entries: [
        OcrEntry(
          id: 'fruit',
          imageBytes: picture,
          blocks: const [
            ['Café menu'],
            ['The apple is red'],
          ],
          phase: OcrPhase.done,
        ),
        OcrEntry(
          id: 'other',
          imageBytes: picture,
          blocks: const [
            ['A green pear'],
          ],
          phase: OcrPhase.done,
        ),
      ],
    );
  }
}
