import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubLlm implements LlmService {
  _StubLlm(this.reply);
  final String reply;
  int calls = 0;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    calls++;
    yield TextDelta(reply);
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A saved word with no Forms & Synonyms can fetch it on demand, and the result
/// is cached in BOTH places — so it is paid for once, not on every visit.
void main() {
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  const bare = YoudaoEntry(
    word: 'assumption',
    direction: DictDirection.en2zh,
    definitions: ['n. 假设'],
  );

  const reply =
      '{"forms":[{"word":"assume","labelEn":"verb","labelZh":"动词",'
      '"noteEn":"the verb","noteZh":"动词"}],"synonyms":[]}';

  Future<YoudaoEntry?> fetch(_StubLlm llm) =>
      DictionaryController.fetchEnrichment(
        modelRef: 'p/m',
        llm: llm,
        cache: c.read(dictionaryCacheProvider),
        savedWords: c.read(savedWordsRepoProvider),
        entry: bare,
      );

  test(
    'fetching stores the block on the saved word AND in the cache',
    () async {
      await c.read(savedWordsRepoProvider).add('assumption', 'en2zh');
      final llm = _StubLlm(reply);

      final got = await fetch(llm);
      expect(got, isNotNull);
      expect(got!.enrichment!.forms.single.word, 'assume');
      expect(llm.calls, 1);

      // Durable copy on the starred word …
      final stored = await c
          .read(savedWordsRepoProvider)
          .enrichmentOf('assumption', 'en2zh');
      expect(stored, isNotNull);
      expect(jsonDecode(stored!)['forms'], hasLength(1));

      // … and in the dictionary cache, so a re-open needs no model call.
      final cached = await c
          .read(dictionaryCacheProvider)
          .get('assumption', DictDirection.en2zh);
      expect(cached!.enrichment!.forms.single.word, 'assume');
    },
  );

  test('an UNSAVED word still caches, without a saved-word row', () async {
    final llm = _StubLlm(reply);
    expect(await fetch(llm), isNotNull);

    expect(
      await c.read(savedWordsRepoProvider).enrichmentOf('assumption', 'en2zh'),
      isNull,
      reason: 'no row exists to write to',
    );
    final cached = await c
        .read(dictionaryCacheProvider)
        .get('assumption', DictDirection.en2zh);
    expect(cached!.enrichment, isNotNull);
  });

  test('a retry replaces the stored block', () async {
    await c.read(savedWordsRepoProvider).add('assumption', 'en2zh');
    await fetch(_StubLlm(reply));

    const second =
        '{"forms":[{"word":"presume","labelEn":"verb",'
        '"labelZh":"动词","noteEn":"to suppose","noteZh":"假定"}],"synonyms":[]}';
    final out = await fetch(_StubLlm(second));
    expect(out!.enrichment!.forms.single.word, 'presume');

    final stored = await c
        .read(savedWordsRepoProvider)
        .enrichmentOf('assumption', 'en2zh');
    expect(stored, contains('presume'));
    expect(stored, isNot(contains('assume"')));
  });

  test('no model configured -> no call, nothing stored', () async {
    await c.read(savedWordsRepoProvider).add('assumption', 'en2zh');
    final llm = _StubLlm(reply);
    final got = await DictionaryController.fetchEnrichment(
      modelRef: null,
      llm: llm,
      cache: c.read(dictionaryCacheProvider),
      savedWords: c.read(savedWordsRepoProvider),
      entry: bare,
    );
    expect(got, isNull);
    expect(llm.calls, 0);
    expect(
      await c.read(savedWordsRepoProvider).enrichmentOf('assumption', 'en2zh'),
      isNull,
    );
  });

  test('an unusable reply stores nothing', () async {
    await c.read(savedWordsRepoProvider).add('assumption', 'en2zh');
    expect(await fetch(_StubLlm('sorry, no idea')), isNull);
    expect(
      await c.read(savedWordsRepoProvider).enrichmentOf('assumption', 'en2zh'),
      isNull,
    );
  });

  // TOOLS-52: a word starred with Lookup's AI answer (written while the
  // dictionary could not be reached) keeps that answer, and its Hide, when
  // a later lookup finds the word in the dictionary and fetches its block.
  const answer = SavedAiAnswer(
    markdown: 'Meaning: something taken as true (written while offline).',
    modelRef: 'p/m',
    hidden: true,
  );

  test('a block never replaces the AI answer the word was starred with, '
      'and still reaches the cache', () async {
    await c
        .read(savedWordsRepoProvider)
        .upsert(
          SavedWord(
            'assumption',
            'en2zh',
            DateTime(2026, 11, 30),
            enrichment: answer.encode(),
          ),
        );

    final got = await fetch(_StubLlm(reply));
    expect(got!.enrichment!.forms.single.word, 'assume');

    final stored = await c
        .read(savedWordsRepoProvider)
        .enrichmentOf('assumption', 'en2zh');
    expect(stored, answer.encode(), reason: 'the starred answer stays');
    final cached = await c
        .read(dictionaryCacheProvider)
        .get('assumption', DictDirection.en2zh);
    expect(cached!.enrichment!.forms.single.word, 'assume');
  });

  test('a dictionary hit of a word starred with its AI answer keeps the '
      'answer and its Hide in Saved words', () async {
    final lookupDb = AppDatabase(NativeDatabase.memory());
    addTearDown(lookupDb.close);
    final lookup = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(lookupDb),
        llmServiceProvider.overrideWithValue(_StubLlm(reply)),
        youdaoDictionaryServiceProvider.overrideWithValue(_Dictionary()),
      ],
    );
    addTearDown(lookup.dispose);
    await SavedWordsRepo(lookupDb).upsert(
      SavedWord(
        'assumption',
        'en2zh',
        DateTime(2026, 11, 30),
        enrichment: answer.encode(),
      ),
    );
    await lookup.read(dictionaryModelProvider.notifier).set('p/m');

    await lookup
        .read(dictionaryControllerProvider.notifier)
        .lookup('assumption');
    for (var i = 0; i < 20; i++) {
      await pumpEventQueue();
    }

    // Lookup shows the dictionary's entry with the block it fetched …
    final shown = lookup.read(dictionaryControllerProvider);
    expect(shown.phase, DictPhase.done);
    expect(shown.entry!.enrichment!.forms.single.word, 'assume');
    // … and the starred word keeps the answer it was saved with, hidden.
    final saved = (await SavedWordsRepo(lookupDb).all()).single;
    expect(saved.aiAnswer?.markdown, answer.markdown);
    expect(saved.aiAnswer?.hidden, isTrue);
  });
}

/// A dictionary that knows every word asked.
class _Dictionary extends YoudaoDictionaryService {
  _Dictionary() : super(Dio());

  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      YoudaoEntry(
        word: word,
        direction: DictDirection.en2zh,
        definitions: const ['n. 假设'],
      );
}
