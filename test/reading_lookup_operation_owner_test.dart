import 'dart:async';
import 'dart:io';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_request_owner.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/explore_panel_controller.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/web/web_fetcher.dart';
import 'package:buddy/ui/widgets/book_flip_loader.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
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
  final firstRequest = Completer<void>();

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) {
    final stream = StreamController<LlmStreamEvent>();
    streams.add(stream);
    tokens.add(cancel);
    if (!firstRequest.isCompleted) firstRequest.complete();
    // Deliberately ignores cancellation: ownership must discard late events.
    return stream.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Dictionary extends YoudaoDictionaryService {
  _Dictionary() : super(Dio());
  final results = <Completer<YoudaoEntry?>>[];
  final tokens = <LlmCancelToken?>[];

  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) {
    final result = Completer<YoudaoEntry?>();
    results.add(result);
    tokens.add(cancel);
    return result.future;
  }
}

class _Pages extends WebFetcher {
  final results = <Completer<WebPage>>[];
  final tokens = <WebFetchCancel?>[];

  @override
  Future<WebPage> fetchPage(
    String rawUrl, {
    int maxChars = WebFetcher.maxChunkChars,
    WebFetchCancel? cancel,
  }) {
    final result = Completer<WebPage>();
    results.add(result);
    tokens.add(cancel);
    return result.future;
  }
}

const _phrase = YoudaoEntry(
  word: 'take off',
  direction: DictDirection.en2zh,
  isPhrase: true,
  definitions: ['leave the ground'],
);
const _page = WebPage(
  url: 'https://example.test/page',
  title: 'Page',
  markdown: 'Readable page text.',
  totalChars: 19,
);
const _quote =
    '{"en":"One thoughtful sentence with enough words to keep its original meaning intact.",'
    '"zh":"一句话。","author":"Author","source":"Book"}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderContainer c;
  late _Llm llm;
  late _Dictionary dictionary;
  late _Pages pages;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    llm = _Llm();
    dictionary = _Dictionary();
    pages = _Pages();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        youdaoDictionaryServiceProvider.overrideWithValue(dictionary),
        webFetcherProvider.overrideWithValue(pages),
      ],
    );
    await c
        .read(settingsRepoProvider)
        .setBool('dictionary.dailySentence.enabled', false);
    await c.read(scribeModelProvider.notifier).set('p/model');
    c.read(scribeControllerProvider);
    await pumpEventQueue();
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  ScribeController scribe() => c.read(scribeControllerProvider.notifier);
  String card() => c.read(scribeControllerProvider).entries.first.id;

  void formatCard(String id, String input) {
    scribe().setMode(id, ScribeMode.format);
    scribe().setInput(id, input);
    scribe().rename(id, 'Manual title');
  }

  test(
    'Scribe preserves independent cards and discards a stopped late reply',
    () async {
      final firstId = card();
      formatCard(firstId, 'First card');
      scribe().addEntry();
      final secondId = c.read(scribeControllerProvider).entries.last.id;
      formatCard(secondId, 'Second card');
      final first = scribe().run(firstId);
      final second = scribe().run(secondId);
      scribe().stop(firstId);
      expect(llm.tokens[0]!.isCancelled, isTrue);
      expect(llm.tokens[1]!.isCancelled, isFalse);
      llm.streams[0].add(const TextDelta('stale first'));
      await llm.streams[0].close();
      await first;
      llm.streams[1].add(const TextDelta('second output'));
      await llm.streams[1].close();
      await second;
      final entries = c.read(scribeControllerProvider).entries;
      expect(entries.first.phase, ScribePhase.stopped);
      expect(entries.first.output, isEmpty);
      expect(entries.last.phase, ScribePhase.done);
      expect(entries.last.output, 'second output');
    },
  );

  test('Scribe replacement remains stoppable after an older failure', () async {
    final id = card();
    formatCard(id, 'Input');
    final old = scribe().run(id);
    final current = scribe().run(id);
    expect(llm.tokens.first!.isCancelled, isTrue);
    llm.streams.first.add(
      const StreamError(LlmError(LlmErrorKind.authInvalid, 'old')),
    );
    await llm.streams.first.close();
    await old;
    llm.streams.last.add(const TextDelta('partial'));
    await pumpEventQueue();
    scribe().stop(id);
    expect(llm.tokens.last!.isCancelled, isTrue);
    llm.streams.last.add(const TextDelta(' late'));
    await llm.streams.last.close();
    await current;
    expect(c.read(scribeControllerProvider).entries.single.output, 'partial');
    expect(c.read(scribeControllerProvider).entries.single.error, isNull);
  });

  test(
    'Scribe Stop owns page fetch and prevents an old fetch dispatch',
    () async {
      final id = card();
      scribe().rename(id, 'Manual title');
      scribe().setInput(id, 'https://example.test/first');
      final old = scribe().run(id);
      scribe().stop(id);
      expect(pages.tokens.first!.isCancelled, isTrue);
      scribe().setInput(id, 'https://example.test/second');
      final current = scribe().run(id);
      pages.results.last.complete(_page);
      await pumpEventQueue();
      llm.streams.single.add(const TextDelta('{"tldr":"Current page"}'));
      await llm.streams.single.close();
      await current;
      pages.results.first.complete(_page);
      await old;
      expect(llm.streams, hasLength(1));
      expect(
        c.read(scribeControllerProvider).entries.single.summary?.tldr,
        'Current page',
      );
    },
  );

  test('removing a Scribe card cancels its background title', () async {
    final id = card();
    scribe().setMode(id, ScribeMode.format);
    scribe().setInput(id, 'Input');
    final run = scribe().run(id);
    llm.streams.first.add(const TextDelta('Output'));
    await llm.streams.first.close();
    await run;
    await pumpEventQueue();
    expect(llm.streams, hasLength(2));
    scribe().removeEntry(id);
    expect(llm.tokens.last!.isCancelled, isTrue);
    llm.streams.last.add(const TextDelta('Obsolete title'));
    await llm.streams.last.close();
    await pumpEventQueue();
    expect(
      c.read(scribeControllerProvider).entries.any((e) => e.id == id),
      isFalse,
    );
    expect(c.read(scribeControllerProvider).entries.single.title, isNull);
  });

  for (final mode in ScribeMode.values) {
    for (final style
        in mode == ScribeMode.rewrite
            ? RewriteStyle.values
            : [RewriteStyle.refine]) {
      testWidgets(
        'Scribe ${mode.name}/${style.name} swaps full width and restores',
        (tester) async {
          final id = card();
          formatCard(id, 'Input text');
          scribe().setMode(id, mode);
          scribe().setStyle(id, style);
          await tester.pumpWidget(l10nProviderHost(c, const ScribeScreen()));
          await tester.pump();
          final actions = find.byType(FilledButton);
          final originalRects = actions
              .evaluate()
              .map(
                (element) => tester.getRect(
                  find.byElementPredicate((candidate) => candidate == element),
                ),
              )
              .toList();
          expect(originalRects, hasLength(mode == ScribeMode.rewrite ? 3 : 1));
          final width = originalRects.last.right - originalRects.first.left;
          final labels = tester
              .widgetList<Text>(
                find.descendant(of: actions, matching: find.byType(Text)),
              )
              .map((text) => text.data!)
              .toList();
          late Future<void> run;
          await tester.runAsync(() async {
            run = scribe().run(id);
            await pumpEventQueue();
          });
          await tester.pump();
          final stop = find.widgetWithText(FilledButton, 'Stop');
          expect(actions, findsOneWidget);
          expect(tester.getRect(stop).width, width);
          expect(tester.getRect(stop).left, originalRects.first.left);
          final button = tester.widget<FilledButton>(stop);
          final scheme = Theme.of(tester.element(stop)).colorScheme;
          expect(button.style!.side!.resolve({})!.color, scheme.error);
          expect(find.byIcon(Icons.stop), findsOneWidget);
          for (final label in labels) {
            expect(find.widgetWithText(FilledButton, label), findsNothing);
          }
          await tester.tap(stop);
          await tester.pump();
          expect(llm.tokens.single!.isCancelled, isTrue);
          expect(stop, findsNothing);
          expect(actions, findsNWidgets(originalRects.length));
          await tester.runAsync(() async {
            llm.streams.single.add(const TextDelta('Cancelled late text'));
            await llm.streams.single.close();
            await run;
          });
          late Future<void> completed;
          await tester.runAsync(() async {
            completed = scribe().run(id);
            await pumpEventQueue();
          });
          await tester.pump();
          expect(stop, findsOneWidget);
          await tester.runAsync(() async {
            llm.streams.last.add(
              TextDelta(
                mode == ScribeMode.summarize
                    ? '{"title":"Summary","tldr":"Completed text","key_points":["Point"]}'
                    : 'Completed text',
              ),
            );
            await llm.streams.last.close();
            await completed;
          });
          await tester.pump();
          expect(stop, findsNothing);
          expect(actions, findsNWidgets(originalRects.length));
          expect(
            c.read(scribeControllerProvider).entries.single.phase,
            ScribePhase.done,
          );
        },
      );
    }
  }

  testWidgets('Read work continues when its screen is hidden or removed', (
    tester,
  ) async {
    final id = card();
    formatCard(id, 'Input');
    // Started (and finished below) in runAsync: once the stream hands over
    // its first event, a run started in the fake-async zone queues the rest on
    // that zone's microtasks, which runAsync never flushes.
    late Future<void> run;
    await tester.runAsync(() async {
      run = scribe().run(id);
      await pumpEventQueue();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const TickerMode(enabled: true, child: ScribeScreen()),
      ),
    );
    await tester.pump();
    expect(find.widgetWithText(FilledButton, 'Stop'), findsOneWidget);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const TickerMode(enabled: false, child: ScribeScreen()),
      ),
    );
    await tester.pump();
    expect(llm.tokens.single!.isCancelled, isFalse);
    // A Scribe page pushed over the Tools hub is removed when it is left.
    await tester.pumpWidget(l10nProviderHost(c, const SizedBox.shrink()));
    await tester.pump();
    expect(llm.tokens.single!.isCancelled, isFalse);
    expect(
      c.read(scribeControllerProvider).entries.single.phase,
      ScribePhase.working,
    );
    String? saved;
    await tester.runAsync(() async {
      llm.streams.single.add(const TextDelta('after leaving'));
      await llm.streams.single.close();
      await run;
      await pumpEventQueue();
      saved = await c.read(settingsRepoProvider).getString('scribe.history');
    });
    final entry = c.read(scribeControllerProvider).entries.single;
    expect(entry.phase, ScribePhase.done);
    expect(entry.output, 'after leaving');
    expect(saved, contains('after leaving'));
  });

  test('Lookup ignores an older same-word success', () async {
    final ctl = c.read(dictionaryControllerProvider.notifier);
    final old = ctl.lookup('take off');
    await pumpEventQueue();
    final current = ctl.lookup('take off');
    await pumpEventQueue();
    expect(dictionary.tokens.first!.isCancelled, isTrue);
    dictionary.results.first.complete(_phrase);
    await old;
    expect(c.read(dictionaryControllerProvider).phase, DictPhase.working);
    dictionary.results.last.complete(_phrase);
    await current;
    expect(c.read(dictionaryControllerProvider).phase, DictPhase.done);
    expect(c.read(dictionaryControllerProvider).entry, same(_phrase));
  });

  test(
    'Lookup and daily sentence share one owner without cancelling each other',
    () async {
      await c
          .read(settingsRepoProvider)
          .setBool('dictionary.dailySentence.enabled', true);
      await c.read(dictionaryModelProvider.notifier).set('p/model');
      final daily = c.read(dailySentenceProvider.future);
      await pumpEventQueue();
      final ctl = c.read(dictionaryControllerProvider.notifier);
      final lookup = ctl.lookup('take off');
      await pumpEventQueue();
      final owner = c.read(dictionaryRequestOwnerProvider);
      expect(owner.keys.toSet(), {'dailySentence', 'lookup'});
      ctl.clear();
      expect(dictionary.tokens.single!.isCancelled, isTrue);
      expect(llm.tokens.single!.isCancelled, isFalse);
      expect(owner.keys.toSet(), {'dailySentence'});
      dictionary.results.single.complete(_phrase);
      await lookup;
      c.read(dailySentenceProvider.notifier).stop();
      expect(llm.tokens.single!.isCancelled, isTrue);
      llm.streams.single.add(const TextDelta(_quote));
      await llm.streams.single.close();
      await daily;
      expect(owner.isActive, isFalse);
      expect(
        c.read(dailySentenceProvider.notifier).miss,
        DailySentenceMiss.stopped,
      );
      expect(
        await c
            .read(settingsRepoProvider)
            .getString('dictionary.dailySentence'),
        isNull,
      );
    },
  );

  testWidgets(
    'Lookup hidden dictionary request lands in original screen with progress only',
    (tester) async {
      final ctl = c.read(dictionaryControllerProvider.notifier);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const TickerMode(enabled: true, child: DictionaryScreen()),
        ),
      );
      final run = ctl.lookup('take off');
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      expect(find.byType(CircleStopButton), findsNothing);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const TickerMode(enabled: false, child: DictionaryScreen()),
        ),
      );
      await tester.pump();
      expect(dictionary.tokens.single!.isCancelled, isFalse);
      await tester.runAsync(() async {
        dictionary.results.single.complete(_phrase);
        await run;
      });
      expect(c.read(dictionaryControllerProvider).entry, same(_phrase));
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const TickerMode(enabled: true, child: DictionaryScreen()),
        ),
      );
      await tester.pump();
      expect(find.text('leave the ground'), findsOneWidget);
    },
  );

  testWidgets('Lookup requests continue when its screen is removed', (
    tester,
  ) async {
    late Future<DailySentence?> daily;
    await tester.runAsync(() async {
      await c
          .read(settingsRepoProvider)
          .setBool('dictionary.dailySentence.enabled', true);
      await c.read(dictionaryModelProvider.notifier).set('p/model');
      daily = c.read(dailySentenceProvider.future);
      await llm.firstRequest.future;
    });
    await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
    late Future<void> run;
    await tester.runAsync(() async {
      run = c.read(dictionaryControllerProvider.notifier).lookup('take off');
      await pumpEventQueue();
    });
    await tester.pump();
    // A Lookup page pushed over the Tools hub is removed when it is left.
    await tester.pumpWidget(l10nProviderHost(c, const SizedBox.shrink()));
    await tester.pump();
    expect(dictionary.tokens.single!.isCancelled, isFalse);
    expect(llm.tokens.single!.isCancelled, isFalse);
    await tester.runAsync(() async {
      dictionary.results.single.complete(_phrase);
      llm.streams.single.add(const TextDelta(_quote));
      await llm.streams.single.close();
      await run;
      await daily;
    });
    expect(c.read(dictionaryControllerProvider).entry, same(_phrase));
    expect(c.read(dailySentenceProvider).value, isNotNull);
    expect(c.read(dictionaryRequestOwnerProvider).isActive, isFalse);
  });

  testWidgets(
    'daily sentence offers shared Stop and rejects cancelled late JSON',
    (tester) async {
      late Future<DailySentence?> daily;
      await tester.runAsync(() async {
        await c
            .read(settingsRepoProvider)
            .setBool('dictionary.dailySentence.enabled', true);
        await c.read(dictionaryModelProvider.notifier).set('p/model');
        daily = c.read(dailySentenceProvider.future);
        await llm.firstRequest.future;
      });
      await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
      await tester.pump();
      expect(find.byType(CircleStopButton), findsOneWidget);
      await tester.tap(find.byType(CircleStopButton));
      await tester.pump();
      expect(llm.tokens.single!.isCancelled, isTrue);
      await tester.runAsync(() async {
        llm.streams.single.add(const TextDelta(_quote));
        await llm.streams.single.close();
        await daily;
      });
      await tester.pump();
      expect(find.text('Stopped'), findsOneWidget);
      expect(c.read(dailySentenceProvider).value, isNull);
    },
  );

  test('daily sentence keeps the typed provider failure', () async {
    await c
        .read(settingsRepoProvider)
        .setBool('dictionary.dailySentence.enabled', true);
    await c.read(dictionaryModelProvider.notifier).set('p/model');
    final daily = c.read(dailySentenceProvider.future);
    await pumpEventQueue();
    const failure = LlmError(LlmErrorKind.authInvalid, 'private diagnostic');
    llm.streams.single.add(const StreamError(failure));
    await llm.streams.single.close();
    await daily;
    expect(c.read(dailySentenceProvider.notifier).error, same(failure));
    expect(
      c.read(dailySentenceProvider.notifier).miss,
      DailySentenceMiss.failed,
    );
    expect(c.read(dictionaryRequestOwnerProvider).isActive, isFalse);
  });

  testWidgets('daily sentence failure uses localized presenter and Retry', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await c
          .read(settingsRepoProvider)
          .setBool('dictionary.dailySentence.enabled', true);
      await c.read(dictionaryModelProvider.notifier).set('p/model');
      final daily = c.read(dailySentenceProvider.future);
      await llm.firstRequest.future;
      llm.streams.single.add(
        const StreamError(LlmError(LlmErrorKind.authInvalid, 'raw')),
      );
      await llm.streams.single.close();
      await daily;
    });
    await tester.pumpWidget(l10nProviderHost(c, const DictionaryScreen()));
    await tester.pump();
    expect(find.text(AppLocalizationsEn().errorAuth), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.textContaining('raw'), findsNothing);
  });

  test('Youdao Stop aborts a real pending HTTP request', () async {
    final previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previousHttpOverrides);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final requested = Completer<void>();
    final subscription = server.listen((request) {
      if (!requested.isCompleted) requested.complete();
      // Deliberately no response: only cancellation may finish the lookup.
    });
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            options.path = 'http://127.0.0.1:${server.port}${options.uri.path}';
            options.baseUrl = '';
            handler.next(options);
          },
        ),
      );
    try {
      final token = LlmCancelToken();
      final lookup = YoudaoDictionaryService(
        dio,
      ).lookup('take off', cancel: token);
      await requested.future.timeout(const Duration(seconds: 2));
      token.cancel();
      expect(await lookup.timeout(const Duration(seconds: 1)), isNull);
    } finally {
      dio.close(force: true);
      await subscription.cancel();
      await server.close(force: true);
    }
  });

  testWidgets('saved enrichment header stop cancels and restores refresh', (
    tester,
  ) async {
    const entry = YoudaoEntry(
      word: 'take',
      direction: DictDirection.en2zh,
      definitions: ['v. 拿'],
    );
    await tester.runAsync(() async {
      await c.read(dictionaryModelProvider.notifier).set('p/model');
      await c.read(savedWordsRepoProvider).add('take', 'en2zh');
      await c.read(dictionaryCacheProvider).put(entry);
    });
    await tester.pumpWidget(l10nProviderHost(c, const SavedWordsScreen()));
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();
    await tester.tap(find.text('take'));
    await tester.pump();
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();
    final refresh = findTooltip('Ask the model again');
    final before = tester.getRect(refresh);
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
    final stop = find.byType(CircleStopButton);
    expect(stop, findsOneWidget);
    expect(find.byType(BookFlipLoader), findsNothing);
    expect(refresh, findsNothing);
    // The refresh button's 28 px highlight, which the Stop replaces.
    expect(tester.widget<CircleStopButton>(stop).diameter, 28);
    await tester.tap(stop);
    await tester.pump();
    expect(llm.tokens.single!.isCancelled, isTrue);
    expect(stop, findsNothing);
    expect(refresh, findsOneWidget);
    expect(tester.getRect(refresh), before);
    await tester.runAsync(() async {
      llm.streams.single.add(const TextDelta('{}'));
      await llm.streams.single.close();
      await pumpEventQueue();
    });
    await tester.pump();
    expect(stop, findsNothing);
    expect(refresh, findsOneWidget);
  });

  testWidgets(
    'a saved card asking the model again is registered until it ends or the '
    'card closes',
    (tester) async {
      addTearDown(ActivityRegistry.instance.reset);
      const entry = YoudaoEntry(
        word: 'take',
        direction: DictDirection.en2zh,
        definitions: ['v. 拿'],
      );
      await tester.runAsync(() async {
        await c.read(dictionaryModelProvider.notifier).set('p/model');
        await c.read(savedWordsRepoProvider).add('take', 'en2zh');
        await c.read(dictionaryCacheProvider).put(entry);
      });
      await tester.pumpWidget(l10nProviderHost(c, const SavedWordsScreen()));
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      Future<void> askAgain() async {
        await tester.tap(find.text('take'));
        await tester.pump();
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        final refresh = findTooltip('Ask the model again');
        await tester.ensureVisible(refresh);
        await tester.tap(refresh);
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
      }

      expect(ActivityRegistry.instance.running, isEmpty);
      await askAgain();
      // It writes the cache and the saved word: Back up waits for it.
      expect(ActivityRegistry.instance.running, [Activity.dictionary]);
      await tester.runAsync(() async {
        llm.streams.single.add(const TextDelta('{}'));
        await llm.streams.single.close();
        await pumpEventQueue();
      });
      await tester.pump();
      expect(ActivityRegistry.instance.running, isEmpty);

      // Leaving the card mid-call releases it, though the reply never ends.
      await tester.tap(findTooltip('Back').hitTestable());
      await tester.pumpAndSettle();
      await askAgain();
      expect(ActivityRegistry.instance.running, [Activity.dictionary]);
      await tester.tap(findTooltip('Back').hitTestable());
      await tester.pumpAndSettle();
      expect(llm.tokens.last!.isCancelled, isTrue);
      expect(ActivityRegistry.instance.running, isEmpty);
    },
  );

  testWidgets(
    'saved word load shows progress only and accepts dictionary content',
    (tester) async {
      await c.read(savedWordsRepoProvider).add('take off', 'en2zh');
      await tester.pumpWidget(l10nProviderHost(c, const SavedWordsScreen()));
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      await tester.tap(find.text('take off'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      expect(dictionary.results, hasLength(1));
      expect(find.byType(CircleStopButton), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsWidgets);
      expect(dictionary.tokens.single!.isCancelled, isFalse);
      await tester.runAsync(() async {
        dictionary.results.single.complete(_phrase);
        await pumpEventQueue();
      });
      await tester.pump();
      await tester.pump();
      expect(find.text('leave the ground'), findsOneWidget);
    },
  );

  testWidgets('popping saved word detail cancels only its pending card', (
    tester,
  ) async {
    await c.read(savedWordsRepoProvider).add('take off', 'en2zh');
    await tester.pumpWidget(l10nProviderHost(c, const SavedWordsScreen()));
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();
    await tester.tap(find.text('take off'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
    expect(dictionary.tokens.single!.isCancelled, isFalse);
    await tester.tap(findTooltip('Back').hitTestable());
    await tester.pumpAndSettle();
    expect(dictionary.tokens.single!.isCancelled, isTrue);
    await tester.runAsync(() async {
      dictionary.results.single.complete(_phrase);
      await pumpEventQueue();
    });
    await tester.pump();
    expect(find.byType(SavedWordsScreen), findsOneWidget);
    expect(find.text('leave the ground'), findsNothing);
  });

  test(
    'explicit dictionary enrichment failure retains the typed cause',
    () async {
      const word = YoudaoEntry(
        word: 'take',
        direction: DictDirection.en2zh,
        definitions: ['to carry'],
      );
      await c.read(dictionaryCacheProvider).put(word);
      final ctl = c.read(dictionaryControllerProvider.notifier);
      await ctl.lookup('take');
      await c.read(dictionaryModelProvider.notifier).set('p/model');
      final refresh = ctl.refreshEnrichment();
      const error = LlmError(LlmErrorKind.authInvalid, 'private key error');
      llm.streams.single.add(const StreamError(error));
      await llm.streams.single.close();
      await refresh;
      expect(c.read(dictionaryControllerProvider).phase, DictPhase.done);
      expect(
        c.read(dictionaryControllerProvider).error,
        AppLocalizationsEn().errorAuth,
      );
      expect(c.read(dictionaryControllerProvider).enrichPending, isFalse);
      expect(c.read(dictionaryControllerProvider).entry?.word, 'take');
    },
  );
}
