import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/explore_panel_controller.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records what the enrichment path asked for and returns a canned reply, so a
/// refresh can be proven to re-ask with the CURRENTLY selected model.
class _StubLlm implements LlmService {
  String reply = '{}';
  bool fail = false;
  int calls = 0;
  String? lastModelRef;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    calls++;
    lastModelRef = req.modelRef;
    if (fail) throw StateError('model unavailable');
    yield TextDelta(reply);
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DictionaryFallbackLlm implements LlmService {
  int calls = 0;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    calls++;
    final term = (req.messages.last.parts.first as TextPart).text;
    yield TextDelta('definition for $term');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PendingDictionaryLlm implements LlmService {
  final Completer<void> release = Completer<void>();

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    await release.future;
    if (cancel?.isCancelled ?? false) return;
    yield const TextDelta('done');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoDictionaryResult extends YoudaoDictionaryService {
  _NoDictionaryResult() : super(Dio());

  int calls = 0;

  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async {
    calls++;
    return null;
  }
}

void main() {
  test(
    'Dictionary only is default and persists; all Lookup AI entrypoints stay off',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final llm = _StubLlm();
      final dictionary = _NoDictionaryResult();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          youdaoDictionaryServiceProvider.overrideWithValue(dictionary),
        ],
      );
      addTearDown(c.dispose);
      expect(c.read(dictionaryModelProvider), isNull);
      await pumpEventQueue();
      expect(c.read(dictionaryModelProvider), isNull);
      final settings = c.read(settingsRepoProvider);
      await c.read(dictionaryModelProvider.notifier).set('p/m');
      await c.read(dictionaryModelProvider.notifier).set('');
      expect(c.read(dictionaryModelProvider), isNull);
      expect(await settings.getString('dictionary.model'), isNull);
      final reopened = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(reopened.dispose);
      expect(reopened.read(dictionaryModelProvider), isNull);
      await pumpEventQueue();
      expect(reopened.read(dictionaryModelProvider), isNull);

      const entry = YoudaoEntry(
        word: 'take',
        direction: DictDirection.en2zh,
        definitions: ['v. 拿'],
      );
      await c.read(dictionaryCacheProvider).put(entry);
      final ctl = c.read(dictionaryControllerProvider.notifier);
      await ctl.lookup('take');
      await ctl.refreshEnrichment();
      expect(c.read(dictionaryControllerProvider).enrichPending, isFalse);
      expect(c.read(dictionaryControllerProvider).entry!.word, 'take');
      await ctl.lookup('notaword');
      expect(
        c.read(dictionaryControllerProvider).error,
        'No dictionary entry found. Try another word.',
      );
      expect(c.read(dictionaryControllerProvider).source, isNot(DictSource.ai));
      await c.read(dailySentenceProvider.future);
      await c.read(dailySentenceProvider.notifier).refresh();
      await c.read(dailySentenceProvider.notifier).setEnabled(true);
      await c.read(dailySentenceProvider.future);
      await DictionaryController.fetchEnrichment(
        modelRef: c.read(dictionaryModelProvider),
        llm: llm,
        cache: c.read(dictionaryCacheProvider),
        savedWords: c.read(savedWordsRepoProvider),
        entry: entry,
      );
      expect(llm.calls, 0);
      // Empty legacy settings have exactly the same dictionary-only meaning.
      await settings.setString('dictionary.model', '');
      c.invalidate(dailySentenceProvider);
      await c.read(dailySentenceProvider.future);
      await c.read(dailySentenceProvider.notifier).refresh();
      expect(llm.calls, 0);
    },
  );
  test(
    'Back restores the previous result without looking it up again',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final llm = _DictionaryFallbackLlm();
      final dictionary = _NoDictionaryResult();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          youdaoDictionaryServiceProvider.overrideWithValue(dictionary),
        ],
      );
      addTearDown(container.dispose);
      await container.read(dictionaryModelProvider.notifier).set('p/m');
      final controller = container.read(dictionaryControllerProvider.notifier);

      await controller.lookup('skiped');
      final previous = container.read(dictionaryControllerProvider);
      await controller.lookup('skipped', pushHistory: true);
      expect(llm.calls, 2);

      controller.back();
      await Future<void>.delayed(Duration.zero);

      final restored = container.read(dictionaryControllerProvider);
      expect(restored.word, 'skiped');
      expect(restored.markdown, previous.markdown);
      expect(restored.canGoBack, isFalse);
      expect(llm.calls, 2, reason: 'Back must not spend another model request');
      expect(
        dictionary.calls,
        2,
        reason: 'Back must not repeat the fast dictionary request either',
      );
    },
  );

  test('drilling down does not save a cancelled loading state', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final llm = _PendingDictionaryLlm();
    final dictionary = _NoDictionaryResult();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        youdaoDictionaryServiceProvider.overrideWithValue(dictionary),
      ],
    );
    addTearDown(container.dispose);
    await container.read(dictionaryModelProvider.notifier).set('p/m');
    final controller = container.read(dictionaryControllerProvider.notifier);

    final first = controller.lookup('skiped');
    await Future<void>.delayed(Duration.zero);
    expect(
      container.read(dictionaryControllerProvider).phase,
      DictPhase.aiFallback,
    );

    unawaited(controller.lookup('skipped', pushHistory: true));
    await Future<void>.delayed(Duration.zero);
    controller.back();

    final restored = container.read(dictionaryControllerProvider);
    expect(
      restored.phase,
      isNot(anyOf(DictPhase.working, DictPhase.aiFallback)),
    );
    expect(restored.enrichPending, isFalse);
    llm.release.complete();
    await first;
  });

  group('direction + phrase detection', () {
    test('CJK input is zh2en, latin is en2zh', () {
      expect(
        YoudaoDictionaryService.detectDirection('你好'),
        DictDirection.zh2en,
      );
      expect(
        YoudaoDictionaryService.detectDirection('hello'),
        DictDirection.en2zh,
      );
      expect(
        YoudaoDictionaryService.detectDirection('café'),
        DictDirection.en2zh,
      );
    });

    test('phrase = whitespace or long', () {
      expect(YoudaoDictionaryService.isPhrase('kick the bucket'), true);
      expect(YoudaoDictionaryService.isPhrase('word'), false);
      expect(YoudaoDictionaryService.isPhrase('a' * 31), true);
    });

    test('audio URL encodes the word + accent type', () {
      final us = YoudaoDictionaryService.audioUrl('hello', us: true);
      final uk = YoudaoDictionaryService.audioUrl('hello', us: false);
      expect(us, contains('audio=hello'));
      expect(us, contains('type=2'));
      expect(uk, contains('type=1'));
    });
  });

  group('YoudaoEntry JSON round-trip', () {
    test('serializes and parses back', () {
      const entry = YoudaoEntry(
        word: 'ephemeral',
        direction: DictDirection.en2zh,
        definitions: ['短暂的'],
        entries: [
          SenseEntry(
            pos: 'adj.',
            definitionEn: 'lasting a very short time',
            definitionZh: '短暂的',
            examples: [ExamplePair(en: 'ephemeral joy', zh: '短暂的快乐')],
          ),
        ],
        phrases: [PhraseRef(head: 'ephemeral art', gloss: '短暂艺术')],
        examples: [ExamplePair(en: 'It was ephemeral.', zh: '它是短暂的。')],
        ipaUs: '/əˈfɛmərəl/',
      );
      final round = YoudaoEntry.fromJson(entry.toJson());
      expect(round.word, 'ephemeral');
      expect(round.direction, DictDirection.en2zh);
      expect(round.entries.single.definitionEn, 'lasting a very short time');
      expect(round.entries.single.examples.single.zh, '短暂的快乐');
      expect(round.phrases.single.head, 'ephemeral art');
      expect(round.ipaUs, '/əˈfɛmərəl/');
      expect(round.isEmpty, false);
    });

    test('empty entry is isEmpty', () {
      const e = YoudaoEntry(word: 'x', direction: DictDirection.en2zh);
      expect(e.isEmpty, true);
    });
  });

  group('WordEnrichment JSON', () {
    const rows = WordEnrichment(
      forms: [
        EnrichmentRow(
          word: 'assume',
          labelEn: 'verb',
          labelZh: '动词',
          noteEn: 'the verb this noun comes from',
          noteZh: '该名词对应的动词',
        ),
      ],
      synonyms: [
        EnrichmentRow(
          word: 'premise',
          labelEn: 'noun',
          labelZh: '名词',
          noteEn: 'an idea an argument is built on',
          noteZh: '论证所依据的前提',
        ),
      ],
    );

    test('survives a round-trip inside an entry', () {
      const entry = YoudaoEntry(
        word: 'assumption',
        direction: DictDirection.en2zh,
        definitions: ['n. 假设'],
        enrichment: rows,
      );
      final round = YoudaoEntry.fromJson(entry.toJson());
      expect(round.enrichment, isNotNull);
      expect(round.enrichment!.forms.single.word, 'assume');
      expect(round.enrichment!.forms.single.labelZh, '动词');
      expect(
        round.enrichment!.forms.single.noteEn,
        'the verb this noun comes from',
      );
      expect(round.enrichment!.synonyms.single.word, 'premise');
      expect(round.enrichment!.synonyms.single.noteZh, '论证所依据的前提');
      expect(round.isEnriched, isTrue);
    });

    test('an entry cached BEFORE enrichment existed still parses', () {
      final legacy = <String, dynamic>{
        'word': 'cat',
        'direction': 'en2zh',
        'isPhrase': false,
        'definitions': ['n. 猫'],
        'entries': <Object>[],
        'phrases': <Object>[],
        'examples': <Object>[],
        'ipaUs': '/kæt/',
      };
      final e = YoudaoEntry.fromJson(legacy);
      expect(e.enrichment, isNull);
      expect(e.isEnriched, isFalse);
      expect(e.word, 'cat');
      expect(e.definitions.single, 'n. 猫');
      expect(e.ipaUs, '/kæt/');
    });

    test('an entry cached with the OLD enrichmentMd string re-enriches', () {
      // enrichmentMd was a previous iteration (a Markdown blob). It must be
      // ignored so the next lookup fetches the structured JSON instead.
      final old = <String, dynamic>{
        'word': 'take',
        'direction': 'en2zh',
        'definitions': ['v. 拿'],
        'enrichmentMd': '### Forms 形态\n| [[took]] | past | x | y |',
      };
      final e = YoudaoEntry.fromJson(old);
      expect(e.enrichment, isNull);
      expect(e.isEnriched, isFalse, reason: 'must re-enrich into JSON');
      expect(e.definitions.single, 'v. 拿');
    });

    test('a row missing any field is dropped, not fatal', () {
      final e = WordEnrichment.fromJson({
        'forms': [
          {'word': 'took', 'labelEn': 'past'}, // missing labelZh/notes
          'not a map',
          7,
          {
            'word': 'taken',
            'labelEn': 'past participle',
            'labelZh': '过去分词',
            'noteEn': 'used with have',
            'noteZh': '与 have 连用',
          },
        ],
      });
      expect(e.forms.single.word, 'taken');
      expect(e.synonyms, isEmpty);
    });

    test('an all-empty enrichment is isEmpty', () {
      expect(const WordEnrichment().isEmpty, isTrue);
      expect(WordEnrichment.fromJson(const {}).isEmpty, isTrue);
      expect(WordEnrichment.fromJson('junk').isEmpty, isTrue);
    });
  });

  group('applyEnrichment (model JSON -> entry)', () {
    const base = YoudaoEntry(
      word: 'assumption',
      direction: DictDirection.en2zh,
      definitions: ['n. 假设'],
    );

    const good =
        '{"forms":[{"word":"assume","labelEn":"verb",'
        '"labelZh":"动词","noteEn":"the verb behind this noun",'
        '"noteZh":"该名词对应的动词"}],'
        '"synonyms":[{"word":"premise","labelEn":"noun","labelZh":"名词",'
        '"noteEn":"supports an argument","noteZh":"论证的基础"}]}';

    test('parses both groups', () {
      final out = DictionaryController.applyEnrichment(base, good);
      expect(out, isNotNull);
      expect(out!.enrichment!.forms.single.word, 'assume');
      expect(out.enrichment!.synonyms.single.word, 'premise');
      expect(out.isEnriched, isTrue);
    });

    test('tolerates a ```json fence and surrounding prose', () {
      final out = DictionaryController.applyEnrichment(
        base,
        'Sure! Here you go:\n```json\n$good\n```\nHope that helps.',
      );
      expect(out!.enrichment!.forms.single.word, 'assume');
    });

    test('accepts a forms-only reply', () {
      const formsOnly =
          '{"forms":[{"word":"assume","labelEn":"verb",'
          '"labelZh":"动词","noteEn":"the verb","noteZh":"动词"}],'
          '"synonyms":[]}';
      final out = DictionaryController.applyEnrichment(base, formsOnly);
      expect(out!.enrichment!.forms, hasLength(1));
      expect(out.enrichment!.synonyms, isEmpty);
    });

    test('prose with no JSON is rejected', () {
      expect(
        DictionaryController.applyEnrichment(
          base,
          'Sorry, I could not find anything.',
        ),
        isNull,
      );
      expect(DictionaryController.applyEnrichment(base, ''), isNull);
    });

    test('malformed JSON is rejected', () {
      expect(DictionaryController.applyEnrichment(base, '{"forms":[{'), isNull);
    });

    test('a reply TRUNCATED mid-object is rejected, not fatal', () {
      // Observed for real: when the model hits its output-token ceiling the
      // reply stops mid-row, so the JSON never closes. It must degrade to the
      // card's "unavailable" note rather than throwing.
      const cut =
          '{"forms":[{"word":"assumptions","labelEn":"plural",'
          '"labelZh":"复数","noteEn":"more than one","noteZh":"复数形式"},'
          '{"word":"assume","labelEn":"verb","labelZh":"动词","note';
      expect(DictionaryController.applyEnrichment(base, cut), isNull);
    });

    test('both groups empty is rejected, so the card shows "unavailable"', () {
      expect(
        DictionaryController.applyEnrichment(
          base,
          '{"forms":[],"synonyms":[]}',
        ),
        isNull,
      );
    });

    test('a reply whose every row is malformed is rejected', () {
      expect(
        DictionaryController.applyEnrichment(
          base,
          '{"forms":[{"word":"x"}],"synonyms":[]}',
        ),
        isNull,
      );
    });

    test('preserves the rest of the entry', () {
      final out = DictionaryController.applyEnrichment(base, good);
      expect(out!.word, 'assumption');
      expect(out.definitions.single, 'n. 假设');
      expect(out.direction, DictDirection.en2zh);
    });
  });

  group('tier-1 enrichment gating', () {
    late AppDatabase db;
    // Set when the enrichment path actually reaches for the LLM.
    late bool llmTouched;

    ProviderContainer makeContainer() => ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        // Reading this is the observable signal that enrichment ran; throwing
        // also proves a failing call degrades silently (entry unchanged).
        llmServiceProvider.overrideWith((ref) {
          llmTouched = true;
          throw StateError('no LLM in tests');
        }),
      ],
    );

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      llmTouched = false;
    });
    tearDown(() => db.close());

    /// Seeds the 30-day cache so tier 1 hits WITHOUT any network.
    Future<void> seed(ProviderContainer c, YoudaoEntry e) =>
        c.read(dictionaryCacheProvider).put(e);

    test('no model configured -> enrichment is skipped entirely', () async {
      final c = makeContainer();
      addTearDown(c.dispose);
      const entry = YoudaoEntry(
        word: 'take',
        direction: DictDirection.en2zh,
        definitions: ['v. 拿'],
      );
      await seed(c, entry);

      await c.read(dictionaryControllerProvider.notifier).lookup('take');
      await Future<void>.delayed(Duration.zero);

      expect(
        llmTouched,
        isFalse,
        reason: 'no dictionary model set -> never call the LLM',
      );
      final state = c.read(dictionaryControllerProvider);
      expect(state.phase, DictPhase.done);
      expect(state.source, DictSource.youdao);
      expect(state.entry!.word, 'take');
      expect(state.entry!.enrichment, isNull);
      expect(
        state.enrichPending,
        isFalse,
        reason: 'nothing is coming, so the card must not animate',
      );
    });

    test('with a model set, a failing LLM leaves the entry intact', () async {
      final c = makeContainer();
      addTearDown(c.dispose);
      await c.read(dictionaryModelProvider.notifier).set('p/m');
      const entry = YoudaoEntry(
        word: 'take',
        direction: DictDirection.en2zh,
        definitions: ['v. 拿'],
      );
      await seed(c, entry);

      await c.read(dictionaryControllerProvider.notifier).lookup('take');
      await Future<void>.delayed(Duration.zero);

      expect(llmTouched, isTrue, reason: 'a model is set -> enrichment runs');
      final state = c.read(dictionaryControllerProvider);
      expect(state.phase, DictPhase.done);
      expect(state.entry!.definitions.single, 'v. 拿');
      expect(state.entry!.enrichment, isNull);
      expect(
        state.enrichPending,
        isFalse,
        reason: 'a failed call must stop the animation, not spin forever',
      );
    });

    test('an already-enriched cache hit is not enriched again', () async {
      final c = makeContainer();
      addTearDown(c.dispose);
      await c.read(dictionaryModelProvider.notifier).set('p/m');
      const entry = YoudaoEntry(
        word: 'take',
        direction: DictDirection.en2zh,
        definitions: ['v. 拿'],
        enrichment: WordEnrichment(
          forms: [
            EnrichmentRow(
              word: 'took',
              labelEn: 'past',
              labelZh: '过去式',
              noteEn: 'simple past',
              noteZh: '一般过去时',
            ),
          ],
        ),
      );
      await seed(c, entry);

      await c.read(dictionaryControllerProvider.notifier).lookup('take');
      await Future<void>.delayed(Duration.zero);

      expect(
        llmTouched,
        isFalse,
        reason: 'cached enrichment means the pass already happened',
      );
      final state = c.read(dictionaryControllerProvider);
      expect(state.entry!.enrichment!.forms.single.word, 'took');
      expect(state.enrichPending, isFalse);
    });

    test('phrases are never enriched', () async {
      final c = makeContainer();
      addTearDown(c.dispose);
      await c.read(dictionaryModelProvider.notifier).set('p/m');
      const entry = YoudaoEntry(
        word: 'kick the bucket',
        direction: DictDirection.en2zh,
        isPhrase: true,
        definitions: ['翘辫子'],
      );
      await seed(c, entry);

      await c
          .read(dictionaryControllerProvider.notifier)
          .lookup('kick the bucket');
      await Future<void>.delayed(Duration.zero);

      expect(llmTouched, isFalse);
      expect(
        c.read(dictionaryControllerProvider).enrichPending,
        isFalse,
        reason: 'phrases get no card, so nothing may be pending',
      );
    });
  });

  group('refreshEnrichment (the card\'s refresh button)', () {
    late AppDatabase db;
    late _StubLlm llm;

    ProviderContainer makeContainer() => ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      llm = _StubLlm();
    });
    tearDown(() => db.close());

    String reply(String word) =>
        '{"forms":[{"word":"$word",'
        '"labelEn":"verb","labelZh":"动词","noteEn":"from $word",'
        '"noteZh":"来自 $word"}],"synonyms":[]}';

    /// Looks a word up with a seeded cache entry so tier 1 hits with no network.
    Future<ProviderContainer> lookedUp({bool alreadyEnriched = false}) async {
      final c = makeContainer();
      await c.read(dictionaryModelProvider.notifier).set('p/first');
      await c
          .read(dictionaryCacheProvider)
          .put(
            YoudaoEntry(
              word: 'assumption',
              direction: DictDirection.en2zh,
              definitions: const ['n. 假设'],
              enrichment: alreadyEnriched
                  ? const WordEnrichment(
                      forms: [
                        EnrichmentRow(
                          word: 'stale',
                          labelEn: 'verb',
                          labelZh: '动词',
                          noteEn: 'old result',
                          noteZh: '旧结果',
                        ),
                      ],
                    )
                  : null,
            ),
          );
      llm.reply = reply('first');
      await c.read(dictionaryControllerProvider.notifier).lookup('assumption');
      await Future<void>.delayed(Duration.zero);
      return c;
    }

    test('re-asks the model and replaces an existing result', () async {
      final c = await lookedUp(alreadyEnriched: true);
      addTearDown(c.dispose);
      // A cached result means the automatic pass was skipped.
      expect(llm.calls, 0);
      expect(
        c
            .read(dictionaryControllerProvider)
            .entry!
            .enrichment!
            .forms
            .single
            .word,
        'stale',
      );

      // The user switches model, then hits refresh.
      await c.read(dictionaryModelProvider.notifier).set('p/second');
      llm.reply = reply('second');
      await c.read(dictionaryControllerProvider.notifier).refreshEnrichment();

      expect(llm.calls, 1, reason: 'refresh must ignore the isEnriched gate');
      expect(
        llm.lastModelRef,
        'p/second',
        reason: 'the retry must use the newly chosen model',
      );
      final state = c.read(dictionaryControllerProvider);
      expect(state.entry!.enrichment!.forms.single.word, 'second');
      expect(state.enrichPending, isFalse);
    });

    test('the replaced result is written back to the cache', () async {
      final c = await lookedUp(alreadyEnriched: true);
      addTearDown(c.dispose);
      llm.reply = reply('second');
      await c.read(dictionaryControllerProvider.notifier).refreshEnrichment();

      final cached = await c
          .read(dictionaryCacheProvider)
          .get('assumption', DictDirection.en2zh);
      expect(
        cached!.enrichment!.forms.single.word,
        'second',
        reason: 'otherwise the next lookup would restore the stale block',
      );
    });

    test(
      'a failed retry clears the pending flag and drops the stale block',
      () async {
        final c = await lookedUp(alreadyEnriched: true);
        addTearDown(c.dispose);
        llm.fail = true;
        await c.read(dictionaryControllerProvider.notifier).refreshEnrichment();

        final state = c.read(dictionaryControllerProvider);
        expect(state.enrichPending, isFalse, reason: 'must not spin forever');
        expect(
          state.entry!.enrichment,
          isNull,
          reason: 'the card falls back to "unavailable", not stale content',
        );
        // The entry itself survives.
        expect(state.entry!.definitions.single, 'n. 假设');
      },
    );

    test('does nothing without a model configured', () async {
      final c = await lookedUp();
      addTearDown(c.dispose);
      final before = llm.calls;
      await c.read(dictionaryModelProvider.notifier).set('');
      await c.read(dictionaryControllerProvider.notifier).refreshEnrichment();
      expect(llm.calls, before);
    });

    test('does nothing for a phrase', () async {
      final c = makeContainer();
      addTearDown(c.dispose);
      await c.read(dictionaryModelProvider.notifier).set('p/m');
      await c
          .read(dictionaryCacheProvider)
          .put(
            const YoudaoEntry(
              word: 'kick the bucket',
              direction: DictDirection.en2zh,
              isPhrase: true,
              definitions: ['翘辫子'],
            ),
          );
      await c
          .read(dictionaryControllerProvider.notifier)
          .lookup('kick the bucket');
      await Future<void>.delayed(Duration.zero);

      await c.read(dictionaryControllerProvider.notifier).refreshEnrichment();
      expect(llm.calls, 0);
    });
  });

  group('SavedWordsRepo', () {
    late AppDatabase db;
    late SavedWordsRepo repo;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      repo = SavedWordsRepo(db);
    });
    tearDown(() => db.close());

    test('add / isSaved / remove / list newest-first', () async {
      expect(await repo.isSaved('hello', 'en2zh'), false);
      await repo.add('hello', 'en2zh');
      await repo.add('你好', 'zh2en');
      expect(await repo.isSaved('hello', 'en2zh'), true);

      final all = await repo.all();
      expect(all.length, 2);
      // Same word, different direction is a distinct entry.
      await repo.add('hello', 'zh2en');
      expect((await repo.all()).length, 3);

      await repo.remove('hello', 'en2zh');
      expect(await repo.isSaved('hello', 'en2zh'), false);
      expect((await repo.all()).length, 2);

      await repo.clear();
      expect((await repo.all()).isEmpty, true);
    });
  });

  group('parseEnZh (fixtures) — POS + language classification', () {
    // Minimal en2zh jsonapi shape: Collins gives an ENGLISH gloss + a POS in a
    // separate field; ec.trs gives the CJK meaning.
    Map<String, dynamic> fixture({
      required String pos,
      required String collinsDefEn,
      required String ecTrZh,
    }) => {
      'ec': {
        'word': [
          {
            'return-phrase': 'compose',
            'usphone': 'kəmˈpoʊz',
            'ukphone': 'kəmˈpəʊz',
            'trs': [
              {
                'tr': [
                  {
                    'l': {
                      'i': [ecTrZh],
                    },
                  },
                ],
              },
            ],
          },
        ],
      },
      'collins_primary': {
        'gramcat': [
          {
            'partofspeech': pos,
            'senses': [
              {'definition': collinsDefEn},
            ],
          },
        ],
      },
    };

    test('Collins definition is stored as English, not Chinese', () {
      final e = YoudaoDictionaryService.parseEnZh(
        fixture(
          pos: 'verb',
          collinsDefEn: 'to write a piece of music, a speech or a letter',
          ecTrZh: 'v. 组成，构成；作曲',
        ),
        'compose',
      );
      final sense = e.entries.single;
      expect(
        sense.definitionEn,
        'to write a piece of music, a speech or a letter',
      );
      expect(
        sense.definitionZh,
        isNull,
        reason: 'English gloss must NOT land in the Chinese slot',
      );
    });

    test('part-of-speech stays in pos, never prefixed into the definition', () {
      final e = YoudaoDictionaryService.parseEnZh(
        fixture(
          pos: 'verb',
          collinsDefEn: 'to write a piece of music',
          ecTrZh: 'v. 作曲',
        ),
        'compose',
      );
      final sense = e.entries.single;
      expect(
        sense.pos,
        'v.',
        reason: 'POS abbreviated consistently (verb -> v.)',
      );
      expect(sense.definitionEn, isNotNull);
      expect(
        sense.definitionEn!.toLowerCase().startsWith('verb'),
        isFalse,
        reason: 'POS must not be concatenated into the meaning',
      );
    });

    test('Chinese meaning comes from ec.trs -> definitions (CJK)', () {
      final e = YoudaoDictionaryService.parseEnZh(
        fixture(pos: 'noun', collinsDefEn: 'a thing', ecTrZh: 'n. 东西'),
        'thing',
      );
      expect(e.definitions, isNotEmpty);
      expect(e.definitions.first.contains('东西'), isTrue);
    });

    test('IPA + audio URLs are populated for a non-phrase word', () {
      final e = YoudaoDictionaryService.parseEnZh(
        fixture(pos: 'verb', collinsDefEn: 'x', ecTrZh: 'v. 作曲'),
        'compose',
      );
      expect(e.ipaUs, '/kəmˈpoʊz/');
      expect(e.ipaUk, '/kəmˈpəʊz/');
      expect(e.audioUs, contains('type=2'));
      expect(e.audioUk, contains('type=1'));
      expect(e.isPhrase, isFalse);
    });

    test('a phrase (whitespace) gets no audio and no phrase chips', () {
      final e = YoudaoDictionaryService.parseEnZh(
        fixture(pos: 'verb', collinsDefEn: 'x', ecTrZh: '组成'),
        'compose a letter',
      );
      expect(e.isPhrase, isTrue);
      expect(e.audioUs, isNull);
      expect(e.audioUk, isNull);
    });

    test('empty json parses to an empty entry (never throws)', () {
      final e = YoudaoDictionaryService.parseEnZh(const {}, 'zzz');
      expect(e.isEmpty, isTrue);
      expect(e.word, 'zzz');
    });
  });
}
