import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// A Hide set in Saved words, or saved with a starred word, holds on every
/// copy of the same result Lookup shows: the page on its back-stack
/// (REG-237.8) and the Forms & Synonyms block after a restore or a star
/// (REG-247.30).

const hiddenLine = 'You hid this result on this device.';
final forms = AppLocalizationsEn().dictionaryFormsSynonyms;

/// Answers Lookup's AI fallback with [answers] for the headword it is sent,
/// and the Forms & Synonyms pass with [block]; counts both.
class _Llm extends Fake implements LlmService {
  final answers = <String, String>{};
  String block = '{}';
  var enrichCalls = 0;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    final system = request.messages.first.parts
        .whereType<TextPart>()
        .map((part) => part.text)
        .join();
    final word = request.messages.last.parts
        .whereType<TextPart>()
        .map((part) => part.text)
        .join();
    if (system.contains('bilingual lexicographer')) {
      enrichCalls++;
      yield TextDelta(block);
    } else if (system.contains('lexicographer')) {
      yield TextDelta(answers[word] ?? 'Meaning: unknown.');
    } else {
      yield const TextDelta('');
    }
    yield const StreamDone(FinishReason.stop);
  }
}

/// Youdao with an entry for every word in [entries] and nothing else.
class _Youdao extends YoudaoDictionaryService {
  _Youdao(this.entries) : super(Dio());
  final Map<String, YoudaoEntry> entries;

  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      entries[word];
}

const water = YoudaoEntry(
  word: 'water',
  direction: DictDirection.en2zh,
  definitions: ['n. 水'],
);

const block = WordEnrichment(
  forms: [
    EnrichmentRow(
      word: 'waters',
      labelEn: 'plural',
      labelZh: '复数',
      noteEn: 'more than one',
      noteZh: '多个',
    ),
  ],
  modelRef: 'p1/m1',
);

/// The model's reply for a block other than [block].
final newBlockReply = jsonEncode({
  'forms': [
    {
      'word': 'watered',
      'labelEn': 'past',
      'labelZh': '过去式',
      'noteEn': 'did it',
      'noteZh': '做过',
    },
  ],
  'synonyms': <Object>[],
});

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;
  late _Llm llm;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    llm = _Llm();
  });
  tearDown(() => db.close());

  ProviderContainer open(Map<String, YoudaoEntry> youdao) {
    final c = ProviderContainer(
      overrides: <Override>[
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        appLocalizationsProvider.overrideWithValue(AppLocalizationsEn()),
        youdaoDictionaryServiceProvider.overrideWithValue(_Youdao(youdao)),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  Future<void> seed() async {
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com',
        keyRef: 'k1',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-4.1',
        displayName: 'GPT-4.1',
      ),
    );
    await SettingsRepo(db).setBool('dictionary.savedWords.cardView', true);
  }

  /// Lets database work started in the test's fake zone finish.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Finder inSaved(Finder finder) =>
      find.descendant(of: find.byType(SavedWordsScreen), matching: finder);

  /// Opens Saved words over Lookup, taps [first] there, then [then] if
  /// given, and goes back to Lookup.
  Future<void> inSavedWords(
    WidgetTester tester,
    Finder first, [
    Finder? then,
  ]) async {
    unawaited(
      Navigator.of(
        tester.element(find.byType(DictionaryScreen)),
      ).push(MaterialPageRoute<void>(builder: (_) => const SavedWordsScreen())),
    );
    for (var i = 0; i < 200 && inSaved(first).evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    await tester.tap(inSaved(first));
    await tester.pumpAndSettle();
    if (then != null) await tester.tap(then);
    await settle(tester);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
  }

  /// Lookup's back arrow.
  Future<void> lookupBack(WidgetTester tester) async {
    await tester.tap(
      find.descendant(
        of: find.byType(DictionaryScreen),
        matching: findTooltip('Back'),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Unfolds Lookup's Forms & synonyms card if it is folded.
  Future<void> openForms(WidgetTester tester) async {
    bool shows(Finder f) => find
        .descendant(of: find.byType(DictionaryScreen), matching: f)
        .evaluate()
        .isNotEmpty;
    if (shows(find.text(hiddenLine)) ||
        shows(find.text('waters')) ||
        shows(find.text('watered'))) {
      return;
    }
    await tester.tap(
      find.descendant(
        of: find.byType(DictionaryScreen),
        matching: find.text(forms),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> lookup(
    WidgetTester tester,
    ProviderContainer c,
    String word, {
    bool pushHistory = false,
  }) async {
    await tester.runAsync(
      () => c
          .read(dictionaryControllerProvider.notifier)
          .lookup(word, pushHistory: pushHistory),
    );
    await settle(tester);
  }

  testWidgets('REG-237.8 Hide and Show in Saved words reach the same answer '
      'on Lookup\'s back-stack', (tester) async {
    llm.answers['frobnicate'] =
        'Meaning: to fiddle with something. Do you mean [[fiddle]]?';
    llm.answers['fiddle'] = 'Meaning: to move the fingers restlessly.';
    final c = open(const {});
    await tester.runAsync(() async {
      await seed();
      await c.read(providersControllerProvider.future);
      await c.read(dictionaryModelProvider.notifier).set('p1/m1');
    });
    await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
    await lookup(tester, c, 'frobnicate');
    final answer = find.textContaining('to fiddle', findRichText: true);
    expect(answer, findsOneWidget);
    // Star the answer, as Lookup's star does.
    await tester.tap(findTooltip('Save'));
    await settle(tester);

    // A "Do you mean" word: frobnicate goes on Lookup's back-stack.
    await lookup(tester, c, 'fiddle', pushHistory: true);
    expect(answer, findsNothing);
    await inSavedWords(tester, findTooltip('Report'), find.text('Hide result'));
    final words = await tester.runAsync(() => SavedWordsRepo(db).all());
    expect(words!.single.aiAnswer!.hidden, isTrue);
    await lookupBack(tester);
    expect(c.read(dictionaryControllerProvider).word, 'frobnicate');
    expect(answer, findsNothing, reason: 'hidden in Saved words');
    expect(find.text(hiddenLine), findsOneWidget);

    await lookup(tester, c, 'fiddle', pushHistory: true);
    await inSavedWords(tester, find.text('Show'));
    await lookupBack(tester);
    expect(answer, findsOneWidget, reason: 'shown again in Saved words');
    expect(find.text(hiddenLine), findsNothing);
  });

  testWidgets('REG-237.8 Show in Saved words reaches the same Forms & '
      'synonyms block on Lookup\'s back-stack', (tester) async {
    final c = open(const {
      'water': water,
      'water bottle': YoudaoEntry(
        word: 'water bottle',
        direction: DictDirection.en2zh,
        isPhrase: true,
        definitions: ['水瓶'],
      ),
    });
    final hidden = water.copyWith(enrichment: block.copyWith(hidden: true));
    await tester.runAsync(() async {
      await seed();
      await c.read(dictionaryModelProvider.notifier).set('p1/m1');
      await c.read(dictionaryCacheProvider).put(hidden);
      await SavedWordsRepo(db).upsert(
        SavedWord(
          'water',
          'en2zh',
          DateTime(2026, 11, 11),
          enrichment: jsonEncode(hidden.enrichment!.toJson()),
        ),
      );
    });
    await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
    await lookup(tester, c, 'water');
    await openForms(tester);
    expect(find.text(hiddenLine), findsOneWidget);

    await lookup(tester, c, 'water bottle', pushHistory: true);
    await inSavedWords(tester, find.text(forms), find.text('Show'));
    final row = await tester.runAsync(() => SavedWordsRepo(db).all());
    expect(
      WordEnrichment.fromJson(jsonDecode(row!.single.enrichment!)).hidden,
      isFalse,
    );
    await lookupBack(tester);
    expect(c.read(dictionaryControllerProvider).word, 'water');
    await openForms(tester);
    expect(find.text(hiddenLine), findsNothing, reason: 'shown in Saved words');
    expect(find.text('waters'), findsOneWidget);
  });

  testWidgets('REG-247.30 a starred word\'s hidden block stays hidden on a '
      'device without the dictionary cache (after a restore), and isn\'t '
      'asked for again or written over', (tester) async {
    llm.block = newBlockReply;
    final c = open(const {'water': water});
    final saved = jsonEncode(block.copyWith(hidden: true).toJson());
    await tester.runAsync(() async {
      await seed();
      await c.read(dictionaryModelProvider.notifier).set('p1/m1');
      // What a restore leaves: the starred word and its hidden block, no
      // dictionary cache (backups don't carry it).
      await SavedWordsRepo(db).upsert(
        SavedWord('water', 'en2zh', DateTime(2026, 11, 11), enrichment: saved),
      );
    });
    await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
    await lookup(tester, c, 'water');
    await openForms(tester);

    expect(find.text(hiddenLine), findsOneWidget);
    expect(find.text('watered'), findsNothing);
    expect(llm.enrichCalls, 0, reason: 'not asked for again');
    final row = await tester.runAsync(() => SavedWordsRepo(db).all());
    expect(row!.single.enrichment, saved);
    final cached = await tester.runAsync(
      () => c.read(dictionaryCacheProvider).get('water', DictDirection.en2zh),
    );
    expect(cached!.enrichment!.hidden, isTrue);
  });

  for (final hideFirst in [false, true]) {
    testWidgets('REG-247.30 a star saves the Forms & synonyms block on screen '
        'with its Hide (${hideFirst ? 'hidden before' : 'hidden after'} '
        'the star)', (tester) async {
      final c = open(const {'water': water});
      await tester.runAsync(() async {
        await seed();
        await c
            .read(dictionaryCacheProvider)
            .put(water.copyWith(enrichment: block));
      });
      await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
      await lookup(tester, c, 'water');
      final ctl = c.read(dictionaryControllerProvider.notifier);
      if (hideFirst) {
        await tester.runAsync(() => ctl.setEnrichmentHidden(true));
        await settle(tester);
      }
      await tester.tap(findTooltip('Save'));
      await settle(tester);
      if (!hideFirst) {
        await tester.runAsync(() => ctl.setEnrichmentHidden(true));
        await settle(tester);
      }

      final row = await tester.runAsync(() => SavedWordsRepo(db).all());
      final stored = row!.single.enrichment;
      expect(stored, isNotNull, reason: 'the block is saved with the word');
      final saved = WordEnrichment.fromJson(jsonDecode(stored!));
      expect(DictionaryController.sameEnrichment(saved, block), isTrue);
      expect(saved.hidden, isTrue);
    });
  }
}
