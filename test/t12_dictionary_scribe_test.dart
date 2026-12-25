import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/title_model_provider.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Llm implements LlmService {
  final streams = <StreamController<LlmStreamEvent>>[];
  final tokens = <LlmCancelToken?>[];
  final requests = <ChatTurnRequest>[];
  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    requests.add(req);
    tokens.add(cancel);
    final stream = StreamController<LlmStreamEvent>();
    streams.add(stream);
    return stream.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoDictionary extends YoudaoDictionaryService {
  _NoDictionary() : super(Dio());
  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      null;
}

const _entry = YoudaoEntry(
  word: 'take',
  direction: DictDirection.en2zh,
  definitions: ['take definition'],
  enrichment: WordEnrichment(
    forms: [
      EnrichmentRow(
        word: 'took',
        labelEn: 'past',
        labelZh: 'past',
        noteEn: 'past tense',
        noteZh: 'past tense',
      ),
    ],
  ),
);
const _phrase = YoudaoEntry(
  word: 'take off',
  direction: DictDirection.en2zh,
  isPhrase: true,
  definitions: ['phrase definition'],
);

void main() {
  late AppDatabase db;
  late ProviderContainer c;
  late _Llm llm;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    llm = _Llm();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        youdaoDictionaryServiceProvider.overrideWithValue(_NoDictionary()),
      ],
    );
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  Future<void> seed() async {
    await c.read(dictionaryCacheProvider).put(_entry);
    await c.read(dictionaryCacheProvider).put(_phrase);
    await c.read(dictionaryModelProvider.notifier).set('p/m');
    await c.read(dictionaryControllerProvider.notifier).lookup('take');
  }

  test('refresh after drill-down Back uses a live token', () async {
    // Given a returned headword whose previous operation was cancelled by Back.
    await seed();
    final ctl = c.read(dictionaryControllerProvider.notifier);
    await ctl.lookup('take off', pushHistory: true);
    ctl.back();
    // When the user asks the model again.
    final refresh = ctl.refreshEnrichment();
    await pumpEventQueue();
    llm.streams.last.add(const TextDelta('{}'));
    await llm.streams.last.close();
    await refresh;
    // Then a failed refresh finishes instead of spinning on a cancelled token.
    expect(llm.tokens.last!.isCancelled, isFalse);
    expect(c.read(dictionaryControllerProvider).enrichPending, isFalse);
  });

  test('older same-word refresh cannot finish a newer refresh', () async {
    // Given overlapping refreshes for the same headword.
    await seed();
    final ctl = c.read(dictionaryControllerProvider.notifier);
    final old = ctl.refreshEnrichment();
    await pumpEventQueue();
    final newer = ctl.refreshEnrichment();
    await pumpEventQueue();
    // When the old stream completes first.
    llm.streams.first.add(const TextDelta('{}'));
    await llm.streams.first.close();
    await old;
    // Then the new operation retains its pending state.
    expect(c.read(dictionaryControllerProvider).enrichPending, isTrue);
    llm.streams.last.add(const TextDelta('{}'));
    await llm.streams.last.close();
    await newer;
  });

  for (final tool in ['dictionary', 'scribe']) {
    test(
      '$tool presents non-LLM failures without raw exception text',
      () async {
        // Given a configured tool.
        late Future<void> run;
        if (tool == 'dictionary') {
          await c.read(dictionaryModelProvider.notifier).set('p/m');
          run = c.read(dictionaryControllerProvider.notifier).lookup('unknown');
        } else {
          await c.read(scribeModelProvider.notifier).set('p/m');
          final ctl = c.read(scribeControllerProvider.notifier);
          final id = c.read(scribeControllerProvider).entries.first.id;
          ctl.setInput(id, 'input');
          run = ctl.run(id);
        }
        await pumpEventQueue();
        // When a non-LLM exception interrupts the stream.
        final error = StateError('non-LLM failure');
        llm.streams.single.addError(error);
        await llm.streams.single.close();
        await run;
        // Unknown exceptions use the localized shared fallback.
        final l10n = lookupAppLocalizations(const Locale('en'));
        expect(
          tool == 'dictionary'
              ? c.read(dictionaryControllerProvider).error
              : c.read(scribeControllerProvider).entries.first.error,
          l10n.errorGeneral,
        );
        expect(
          tool == 'dictionary'
              ? c.read(dictionaryControllerProvider).llmError
              : c.read(scribeControllerProvider).entries.first.llmError,
          isNull,
        );
      },
    );

    test('$tool explains a typed context-length error', () async {
      // Given a configured tool with an uncached input.
      const error = LlmError(
        LlmErrorKind.contextLengthExceeded,
        'provider detail',
      );
      late Future<void> run;
      if (tool == 'dictionary') {
        await c.read(dictionaryModelProvider.notifier).set('p/m');
        run = c.read(dictionaryControllerProvider.notifier).lookup('unknown');
      } else {
        await c.read(scribeModelProvider.notifier).set('p/m');
        final ctl = c.read(scribeControllerProvider.notifier);
        final id = c.read(scribeControllerProvider).entries.first.id;
        ctl.setInput(id, 'input');
        run = ctl.run(id);
      }
      await pumpEventQueue();
      // When the LLM emits its typed failure.
      llm.streams.single.add(const StreamError(error));
      await llm.streams.single.close();
      await run;
      // XC-66.2: tools give the tool-neutral explanation, not Chat advice or raw detail.
      final actual = tool == 'dictionary'
          ? c.read(dictionaryControllerProvider).error
          : c.read(scribeControllerProvider).entries.first.error;
      expect(
        actual,
        lookupAppLocalizations(const Locale('en')).toolErrorContextLength,
      );
      expect(
        tool == 'dictionary'
            ? c.read(dictionaryControllerProvider).llmError
            : c.read(scribeControllerProvider).entries.first.llmError,
        same(error),
      );
    });
  }
  for (final mode in ScribeMode.values) {
    for (final reason in [FinishReason.length, FinishReason.contentFilter]) {
      for (final chunk
          in mode == ScribeMode.summarize
              ? ['', '{"tldr":"cut off', '{}']
              : ['', '   ']) {
        test(
          'Scribe retains $mode after $reason with unusable "$chunk"',
          () async {
            await c.read(scribeModelProvider.notifier).set('p/m');
            final ctl = c.read(scribeControllerProvider.notifier);
            await pumpEventQueue();
            final id = c.read(scribeControllerProvider).entries.first.id;
            ctl.rename(id, 'My note');
            ctl.setInput(id, 'source');
            ctl.setMode(id, mode);
            final initial = ctl.run(id);
            await pumpEventQueue();
            llm.streams.last.add(
              TextDelta(
                mode == ScribeMode.summarize
                    ? '{"tldr":"Retained useful summary"}'
                    : 'Retained useful Markdown',
              ),
            );
            llm.streams.last.add(const StreamDone(FinishReason.stop));
            await llm.streams.last.close();
            await initial;
            final l10n = lookupAppLocalizations(const Locale('en'));
            final prior = c.read(scribeControllerProvider).entries.first;
            final rerun = ctl.run(id);
            await pumpEventQueue();
            llm.streams.last.add(TextDelta(chunk));
            llm.streams.last.add(StreamDone(reason));
            await llm.streams.last.close();
            await rerun;
            final retained = c.read(scribeControllerProvider).entries.first;
            expect(retained.renderedOutput(l10n), prior.renderedOutput(l10n));
            expect(retained.phase, ScribePhase.error);
            expect(
              retained.error,
              reason == FinishReason.length
                  ? l10n.chatReplyLimit
                  : l10n.chatReplySafety,
            );
            expect(retained.finishReason, isNull);
            final deadline = DateTime.now().add(const Duration(seconds: 8));
            ScribeEntry? restored;
            while (DateTime.now().isBefore(deadline)) {
              final raw = await c
                  .read(settingsRepoProvider)
                  .getString('scribe.history');
              if (raw != null) {
                restored = ScribeEntry.fromJson(
                  (jsonDecode(raw) as List).first as Map<String, dynamic>,
                );
                if (restored.renderedOutput(l10n) ==
                        prior.renderedOutput(l10n) &&
                    restored.finishReason == null) {
                  break;
                }
              }
              await Future<void>.delayed(const Duration(milliseconds: 20));
            }
            expect(restored!.renderedOutput(l10n), prior.renderedOutput(l10n));
            expect(restored.finishReason, isNull);
          },
        );
      }
    }
  }
  test(
    'Scribe accepts a useful structured summary even on token limit',
    () async {
      await c.read(scribeModelProvider.notifier).set('p/m');
      final ctl = c.read(scribeControllerProvider.notifier);
      await pumpEventQueue();
      final id = c.read(scribeControllerProvider).entries.first.id;
      ctl.rename(id, 'My note');
      ctl.setInput(id, 'source');
      final run = ctl.run(id);
      await pumpEventQueue();
      llm.streams.last.add(
        const TextDelta('{"tldr":"Useful partial summary"}'),
      );
      llm.streams.last.add(const StreamDone(FinishReason.length));
      await llm.streams.last.close();
      await run;
      final entry = c.read(scribeControllerProvider).entries.first;
      expect(entry.summary, isNotNull);
      expect(
        entry.renderedOutput(lookupAppLocalizations(const Locale('en'))),
        contains('Useful partial summary'),
      );
      expect(entry.output, isEmpty);
      expect(entry.finishReason, FinishReason.length);
    },
  );

  for (final dedicated in [false, true]) {
    test(
      'Scribe titles use ${dedicated ? 'Title model' : 'Scribe fallback'}',
      () async {
        await c.read(scribeModelProvider.notifier).set('p/scribe');
        if (dedicated) {
          final providers = c.read(providerRepoProvider);
          await providers.upsertProvider(
            const ent.Provider(
              id: 'p',
              name: 'Provider',
              kind: ProviderKind.openai,
              baseUrl: 'https://example.test',
              keyRef: 'test.key',
            ),
          );
          await providers.upsertModel(
            const ent.Model(
              id: 'title',
              providerId: 'p',
              apiName: 'title',
              displayName: 'Title',
            ),
          );
          await c.read(titleModelRefProvider.notifier).set('p/title');
        }
        final ctl = c.read(scribeControllerProvider.notifier);
        await pumpEventQueue();
        final id = c.read(scribeControllerProvider).entries.first.id;
        ctl.setMode(id, ScribeMode.format);
        ctl.setInput(id, 'notes about cooking');
        final running = ctl.run(id);
        await pumpEventQueue();
        llm.streams.single.add(const TextDelta('Organized cooking notes'));
        await llm.streams.single.close();
        await running;
        await pumpEventQueue();
        expect(llm.requests.first.modelRef, 'p/scribe');
        expect(llm.requests.last.modelRef, dedicated ? 'p/title' : 'p/scribe');
        llm.streams.last.add(const TextDelta('Cooking notes'));
        await llm.streams.last.close();
        await pumpEventQueue();
        expect(
          c.read(scribeControllerProvider).entries.first.title,
          'Cooking notes',
        );
      },
    );
  }

  testWidgets('pushed phrase keeps tab state and Back pops after drill-down', (
    tester,
  ) async {
    // Given a Lookup tab showing a headword.
    await seed();
    await c
        .read(settingsRepoProvider)
        .setBool('dictionary.dailySentence.enabled', false);
    final previous = c.read(dictionaryControllerProvider);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      const DictionaryScreen(initialWord: 'take off'),
                ),
              ),
              child: const Text('Open phrase'),
            ),
          ),
        ),
      ),
    );
    // When the Saved-words style phrase page is pushed.
    await tester.tap(find.text('Open phrase'));
    await tester.pumpAndSettle();
    expect(c.read(dictionaryControllerProvider), same(previous));
    final screen = tester.element(find.byType(TextField));
    final local = ProviderScope.containerOf(screen);
    await local
        .read(dictionaryControllerProvider.notifier)
        .lookup('take', pushHistory: true);
    await tester.pumpAndSettle();
    // Then Back first returns within the page, then pops to the caller.
    await tester.tap(findTooltip('Back'));
    await tester.pumpAndSettle();
    expect(local.read(dictionaryControllerProvider).word, 'take off');
    await tester.tap(findTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Open phrase'), findsOneWidget);
    expect(c.read(dictionaryControllerProvider), same(previous));
  });
}
