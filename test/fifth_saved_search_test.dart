import 'dart:ui' show Tristate;

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/list_search.dart';

final _en = AppLocalizationsEn();

class _Translate extends TranslateController {
  @override
  TranslateState build() => TranslateState(
    entries: const [
      TranslationEntry(id: 'one', source: 'First source', translation: '天气很好'),
      TranslationEntry(
        id: 'two',
        source: 'Second source',
        translation: 'Other result',
      ),
    ],
    imageEntries: [
      // A picture's text: what was read in it and its translations.
      const ImageEntry(
        id: 'image-one',
        attachmentId: 'missing-one',
        boxes: [
          OcrBox(
            box: [0.1, 0.1, 0.5, 0.2],
            src: 'Museum tickets',
            tgt: '博物馆门票',
          ),
        ],
        resultText: '博物馆门票',
      ),
      const ImageEntry(
        id: 'image-two',
        attachmentId: 'missing-two',
        boxes: [
          OcrBox(
            box: [0.1, 0.1, 0.5, 0.2],
            src: 'Other text',
            tgt: 'Other result',
          ),
        ],
        resultText: 'Other result',
      ),
      // Pictures with no text hold only a status line (TR-47 line 8).
      ImageEntry(
        id: 'image-none',
        attachmentId: 'missing-none',
        resultText: _en.ocrErrorNoText,
      ),
      ImageEntry(
        id: 'image-nothing',
        attachmentId: 'missing-nothing',
        resultText: _en.translateNothingNeeded,
      ),
    ],
  );
}

class _Scribe extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [
      ScribeEntry(
        id: 'one',
        input: 'First source',
        output: 'Weather forecast',
        mode: ScribeMode.format,
      ),
      ScribeEntry(
        id: 'two',
        input: 'Second source',
        output: 'Other result',
        mode: ScribeMode.format,
      ),
    ],
  );
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState();
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        translateControllerProvider.overrideWith(_Translate.new),
        scribeControllerProvider.overrideWith(_Scribe.new),
        drawControllerProvider.overrideWith(_Draw.new),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.checking()),
        ),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  test(
    'Call search matches titles and transcript literals without duplicates',
    () async {
      for (final id in ['one', 'two']) {
        await db
            .into(db.callSessions)
            .insert(
              CallSessionsCompanion.insert(
                id: id,
                language: const Value('en'),
                title: Value(id == 'one' ? 'Morning' : 'Evening'),
                createdAt: 1,
                updatedAt: id == 'one' ? 2 : 1,
              ),
            );
      }
      for (final id in ['first', 'second']) {
        await db
            .into(db.callTurns)
            .insert(
              CallTurnsCompanion.insert(
                id: id,
                sessionId: 'one',
                role: 'user',
                content: '天气很好, 100% certain',
                seq: id == 'first' ? 0 : 1,
                createdAt: 1,
              ),
            );
      }
      final repo = CallRepo(db);
      expect((await repo.searchSessions('天气')).map((r) => r.id), ['one']);
      expect((await repo.searchSessions('100%')).map((r) => r.id), ['one']);
      expect((await repo.searchSessions('MORNING')).map((r) => r.id), ['one']);
      expect(await repo.searchSessions('_'), isEmpty);
      expect((await repo.searchSessions(' ')).map((r) => r.id), ['one', 'two']);
      await (db.update(db.callTurns)..where((t) => t.sessionId.equals('one')))
          .write(const CallTurnsCompanion(content: Value('Replacement')));
      expect(await repo.searchSessions('天气'), isEmpty);
    },
  );

  testWidgets('Draw finds later edit prompts after a session was renamed', (
    tester,
  ) async {
    for (var i = 0; i < 2; i++) {
      await db
          .into(db.drawings)
          .insert(
            DrawingsCompanion.insert(
              id: 'drawing$i',
              sessionId: const Value('session'),
              sessionTitle: const Value('Renamed canvas'),
              prompt: i == 0 ? 'A cat' : 'Add a blue umbrella',
              modelRef: 'p/m',
              attachmentId: '',
              createdAt: i + 1,
            ),
          );
    }
    await tester.pumpWidget(
      l10nProviderHost(container, const Scaffold(body: DrawHistoryDrawer())),
    );
    await tester.pumpAndSettle();
    expect(container.read(drawHistoryProvider).requireValue.single.prompts, [
      'Add a blue umbrella',
      'A cat',
    ]);
    await tester.enterText(find.byType(TextField), 'UMBRELLA');
    await tester.pumpAndSettle();
    expect(find.text('Renamed canvas'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pumpAndSettle();
    expect(find.text('Renamed canvas'), findsNothing);
  });

  testWidgets('Workshop reuses indexed body search and excludes Chat', (
    tester,
  ) async {
    for (final kind in SessionKind.values) {
      await db
          .into(db.sessions)
          .insert(
            SessionsCompanion.insert(
              id: kind.name,
              title: Value('${kind.name} title'),
              kind: Value(kind.name),
              createdAt: 1,
              updatedAt: 1,
            ),
          );
      await db
          .into(db.messages)
          .insert(
            MessagesCompanion.insert(
              id: '${kind.name}-message',
              sessionId: kind.name,
              role: 'user',
              parts: '[{"t":"text","text":"天气 blue umbrella"}]',
              createdAt: 1,
            ),
          );
    }
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Scaffold(
          body: WorkshopSessionsDrawer(
            currentId: null,
            onOpen: (_) {},
            onNew: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '天气');
    await tester.pumpAndSettle();
    expect(find.text('workshop title'), findsOneWidget);
    expect(find.text('chat title'), findsNothing);
    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pumpAndSettle();
    expect(find.text('workshop title'), findsNothing);
  });

  testWidgets(
    'Translate filter matches translated text and clears back to all cards',
    (tester) async {
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      await tester.pumpAndSettle();
      await openListSearch(tester);
      final search = find.descendant(
        of: find.byType(HistorySearchField).first,
        matching: find.byType(TextField),
      );
      await tester.enterText(search, '天气');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('one')), findsOneWidget);
      expect(find.byKey(const ValueKey('two')), findsNothing);
      await tester.enterText(search, '');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('two')), findsOneWidget);
    },
  );

  testWidgets('Translate image filter matches recognized and translated text', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await tester.pumpAndSettle();
    await openListSearch(tester);
    final search = find.descendant(
      of: find.byKey(const ValueKey('translate.search')),
      matching: find.byType(TextField),
    );
    await tester.enterText(search, 'TICKETS');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('image-one')), findsOneWidget);
    expect(find.byKey(const ValueKey('image-two')), findsNothing);

    await tester.enterText(search, '门票');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('image-one')), findsOneWidget);
    expect(find.byKey(const ValueKey('image-two')), findsNothing);
  });

  // TR-47 line 8: a picture's status line isn't its text.
  for (final query in ['found', 'text', 'needed']) {
    testWidgets('Translate Search "$query" lists no picture for its status '
        'line', (tester) async {
      tester.view.physicalSize = const Size(1280, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      await tester.pumpAndSettle();
      // With no query every picture is listed, those with no text too.
      for (final id in ['image-none', 'image-nothing']) {
        expect(find.byKey(ValueKey(id)), findsOneWidget, reason: id);
      }
      await openListSearch(tester);
      await tester.enterText(
        find.descendant(
          of: find.byKey(const ValueKey('translate.search')),
          matching: find.byType(TextField),
        ),
        query,
      );
      await tester.pumpAndSettle();
      for (final id in ['image-none', 'image-nothing', 'image-one']) {
        expect(find.byKey(ValueKey(id)), findsNothing, reason: id);
      }
      expect(
        find.byKey(const ValueKey('image-two')),
        query == 'text' ? findsOneWidget : findsNothing,
        reason: 'its recognized text "Other text"',
      );
    });
  }

  testWidgets('Scribe filter matches output instead of only input', (
    tester,
  ) async {
    await tester.pumpWidget(l10nProviderHost(container, const ScribeScreen()));
    await tester.pumpAndSettle();
    await openListSearch(tester);
    await tester.enterText(
      find.descendant(
        of: find.byType(HistorySearchField),
        matching: find.byType(TextField),
      ),
      'FORECAST',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('one')), findsOneWidget);
    expect(find.byKey(const ValueKey('two')), findsNothing);
  });

  testWidgets('Saved words filter preserves storage and shows no matches', (
    tester,
  ) async {
    final repo = container.read(savedWordsRepoProvider);
    await repo.add('umbrella', 'en2zh');
    await repo.add('weather', 'en2zh');
    await tester.pumpWidget(
      l10nProviderHost(container, const SavedWordsScreen()),
    );
    await tester.pumpAndSettle();
    // Search opens from the top bar (owner, 2026-12-01).
    await tester.tap(find.byType(HistorySearchToggle));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'UMBRELLA');
    await tester.pumpAndSettle();
    expect(find.text('umbrella'), findsOneWidget);
    expect(find.text('weather'), findsNothing);
    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pumpAndSettle();
    expect(find.text('No matches'), findsOneWidget);
    expect((await repo.all()).length, 2);
  });

  // Owner, 2026-11-22: Translate and Scribe search as Chat and Draw do, from
  // a Search in the top bar; the field shows only once that is pressed.
  for (final (name, screen) in [
    ('Translate', const TranslateScreen() as Widget),
    ('Scribe', const ScribeScreen()),
  ]) {
    testWidgets('$name: Search in the top bar shows the field, focused; '
        'pressed again it hides it and every card is back', (tester) async {
      await tester.pumpWidget(l10nProviderHost(container, screen));
      await tester.pumpAndSettle();
      final field = find.byType(HistorySearchField);
      final toggle = find.byType(HistorySearchToggle);
      expect(field, findsNothing);
      expect(
        find.descendant(of: find.byType(AppBar), matching: toggle),
        findsOneWidget,
      );

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(field, findsOneWidget);
      final text = find.descendant(of: field, matching: find.byType(TextField));
      expect(tester.widget<TextField>(text).autofocus, isTrue);
      expect(
        tester.getSemantics(toggle).flagsCollection.isToggled,
        Tristate.isTrue,
      );
      await tester.enterText(text, 'Other');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('one')), findsNothing);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(find.byKey(const ValueKey('one')), findsOneWidget);
      // Opened again, it starts empty.
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(
              find.descendant(of: field, matching: find.byType(TextField)),
            )
            .controller!
            .text,
        isEmpty,
      );
    });
  }
}
