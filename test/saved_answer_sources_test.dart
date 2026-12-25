import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

const answer =
    'In Python, the second item of a list is values[1], and the first is '
    'values[0]. Lists changed in October 2025[4].';
const live =
    'In Python, the second item of a list is values[1], and the first is '
    'values[0]. Lists changed in October 2025.';
const before =
    'In Python, the second item of a list is values, and the first is '
    'values[0]. Lists changed in October 2025.';

/// REG-321.1 B (owner, 2026-11-30): saving a Lookup answer also stores the
/// source numbers it had, and Saved words reads its markers as the live
/// answer did: "values[1]" stays where it had no source 1, and a real marker
/// ("October 2025[4]") still goes. An answer saved before keeps today's
/// reading, every marker from 1 removed. Saved words dropped "[1]" after a
/// word from every saved answer, as it kept no sources.
void main() {
  group('the stored answer', () {
    test('keeps its source numbers, sorted, through Hide', () {
      const saved = SavedAiAnswer(
        markdown: answer,
        modelRef: 'p1/m1',
        citationNumbers: {7, 4},
      );
      final json = jsonDecode(saved.encode()) as Map<String, Object?>;
      expect(json['sources'], [4, 7]);
      final read = SavedAiAnswer.parse(saved.encode())!;
      expect(read.citationNumbers, {4, 7});
      expect(read.copyWith(hidden: true).citationNumbers, {4, 7});
      expect(
        SavedAiAnswer.parse(
          read.copyWith(hidden: true).encode(),
        )!.citationNumbers,
        {4, 7},
      );
    });

    test('an answer with no sources keeps that it had none', () {
      const saved = SavedAiAnswer(markdown: answer, citationNumbers: {});
      expect(SavedAiAnswer.parse(saved.encode())!.citationNumbers, isEmpty);
    });

    test('an answer saved before keeps none: null', () {
      final old = jsonEncode({'aiMarkdown': answer, 'modelRef': 'p1/m1'});
      expect(SavedAiAnswer.parse(old)!.citationNumbers, isNull);
      expect(SavedAiAnswer.parse(old)!.encode(), isNot(contains('sources')));
    });
  });

  late AppDatabase db;
  String? copied;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    copied = null;
  });
  tearDown(() => db.close());

  Future<void> pump(
    WidgetTester tester,
    Widget screen, [
    List<Override> overrides = const [],
  ]) async {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(_Speech()),
        ...overrides,
      ],
    );
    addTearDown(c.dispose);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(l10nProviderHost(c, screen));
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();
  }

  Future<void> until(WidgetTester tester, Finder finder) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (finder.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pumpAndSettle();
    }
  }

  /// Saved words, in card view, showing [enrichment]'s answer; its text as
  /// drawn and as Copy takes it.
  Future<(String, String?)> savedWords(
    WidgetTester tester,
    String enrichment,
  ) async {
    await tester.runAsync(() async {
      await SettingsRepo(db).setBool('dictionary.savedWords.cardView', true);
      await SavedWordsRepo(db).upsert(
        SavedWord(
          'list',
          'en2zh',
          DateTime(2026, 11, 30),
          enrichment: enrichment,
        ),
      );
    });
    await pump(tester, const SavedWordsScreen());
    await until(tester, find.byType(CopyButton));
    final drawn = find.textContaining('In Python', findRichText: true);
    expect(drawn, findsWidgets);
    final text = tester
        .widgetList<RichText>(
          find.descendant(
            of: find.byType(SavedWordsScreen),
            matching: find.byType(RichText),
          ),
        )
        .map((w) => w.text.toPlainText())
        .firstWhere((t) => t.contains('In Python'));
    await tester.ensureVisible(find.byType(CopyButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CopyButton));
    await tester.pumpAndSettle();
    return (text, copied);
  }

  testWidgets('saved with source 4 only: "values[1]" stays and "[4]" goes, '
      'drawn and copied, as the live answer read', (tester) async {
    final (drawn, copy) = await savedWords(
      tester,
      const SavedAiAnswer(markdown: answer, citationNumbers: {4}).encode(),
    );
    expect(drawn, live);
    expect(copy, live);
  });

  testWidgets('saved with no sources: every number stays, as live', (
    tester,
  ) async {
    final (drawn, copy) = await savedWords(
      tester,
      const SavedAiAnswer(markdown: answer, citationNumbers: {}).encode(),
    );
    expect(drawn, answer);
    expect(copy, answer);
  });

  testWidgets('saved before: today\'s reading, every number from 1 gone', (
    tester,
  ) async {
    final (drawn, copy) = await savedWords(
      tester,
      jsonEncode({'aiMarkdown': answer}),
    );
    expect(drawn, before);
    expect(copy, before);
  });

  testWidgets("Lookup's star saves the answer with its source numbers", (
    tester,
  ) async {
    await pump(tester, const DictionaryScreen(), [
      dictionaryControllerProvider.overrideWith(_Lookup.new),
      dictionaryModelProvider.overrideWith(_LookupModel.new),
    ]);
    final star = findTooltip('Save');
    await until(tester, star);
    expect(star, findsWidgets);
    await tester.runAsync(() async {
      await tester.tap(star.first);
      await pumpEventQueue();
    });
    await tester.pumpAndSettle();
    final stored = await tester.runAsync(
      () => SavedWordsRepo(db).enrichmentOf('list', 'en2zh'),
    );
    final saved = SavedAiAnswer.parse(stored)!;
    expect(saved.citationNumbers, {4});
    expect(saved.markdown, contains('values[1]'));
  });
}

class _Speech implements SpeechService {
  @override
  String detectReadAloudLanguage(String text) => 'en';

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('test');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lookup extends DictionaryController {
  @override
  DictState build() {
    super.build();
    return DictState(
      phase: DictPhase.done,
      word: 'list',
      direction: DictDirection.en2zh,
      markdown: answer,
      citations: const {
        4: Citation(title: 'Lists', url: 'https://example.com/lists'),
      },
    );
  }
}

class _LookupModel extends DictionaryModelNotifier {
  @override
  String? build() => 'p1/m1';
}
