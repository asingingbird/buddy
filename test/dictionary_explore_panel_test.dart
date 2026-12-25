import 'dart:async';
import 'dart:convert';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/dictionary/explore_panel_controller.dart';
import 'package:buddy/features/dictionary/widgets/explore_panel.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/book_flip_loader.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// The Explore panel's sentence of the day must be CACHED and PERSISTED per
/// local wall-clock day: reopening the tool (or the app) on the same day reuses
/// it, and it is stored keyed by that day so a restart doesn't re-bill the model.
void main() {
  late AppDatabase db;
  late SettingsRepo settings;
  late ProviderContainer container;

  const key = 'dictionary.dailySentence';

  String today() {
    final d = DateTime.now();
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    settings = SettingsRepo(db);
    container = ProviderContainer(
      overrides: [settingsRepoProvider.overrideWithValue(settings)],
    );
  });
  tearDown(() {
    container.dispose();
    db.close();
  });

  test('the prompt asks for a real, sourced quotation and rules out '
      'sensitive subjects and recent lines', () {
    final prompt = dailySentencePrompt(
      kind: 'a poem',
      mood: 'healing and comforting',
      theme: 'friendship',
      avoid: const ['Old line one.', 'Old line two.'],
      seed: 7,
    );
    expect(prompt, contains('real quotation'));
    expect(prompt, contains('a poem'));
    expect(prompt, contains('healing and comforting'));
    expect(prompt, contains('friendship'));
    expect(prompt, contains('{"none":true}'));
    for (final topic in ['politics', 'religion', 'race', 'war']) {
      expect(prompt, contains(topic), reason: topic);
    }
    expect(prompt, contains('- Old line one.'));
    expect(prompt, contains('"author"'));
    expect(prompt, contains('"source"'));
  });

  test('a quote is shown with its source and remembered for a year', () async {
    const line =
        'The best time to plant a tree was twenty years ago. The second best '
        'time is now.';
    final llm = _QueuedQuoteLlm([
      '{"en":"$line","zh":"种一棵树最好的时间是十年前，其次是现在。",'
          '"author":"Chinese proverb","source":"traditional saying"}',
    ]);
    container.dispose();
    container = ProviderContainer(
      overrides: [
        settingsRepoProvider.overrideWithValue(settings),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    await settings.setString('dictionary.model', 'p/m');
    final s = await container.read(dailySentenceProvider.future);
    expect(s?.author, 'Chinese proverb');
    expect(s?.source, 'traditional saying');
    final history =
        jsonDecode(
              (await settings.getString('dictionary.dailySentence.history'))!,
            )
            as List;
    expect(history, [line]);
  });

  test('an unsourced or repeated quote is refused and asked again', () async {
    await settings.setString(
      'dictionary.dailySentence.history',
      jsonEncode([_shownBefore]),
    );
    final llm = _QueuedQuoteLlm([
      // A repeat (same words, different punctuation and case).
      '{"en":"${_shownBefore.toUpperCase().replaceAll(',', ' —')}",'
          '"zh":"之前出现过。","author":"A","source":"B"}',
      // Then a new, sourced quote.
      '{"en":"$_longLine","zh":"新的一句。","author":"C","source":"D"}',
    ]);
    container.dispose();
    container = ProviderContainer(
      overrides: [
        settingsRepoProvider.overrideWithValue(settings),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    await settings.setString('dictionary.model', 'p/m');
    final s = await container.read(dailySentenceProvider.future);
    expect(s?.en, _longLine);
    expect(llm.prompts.first, contains('- $_shownBefore'));

    // A line without author and source is not accepted at all.
    final unsourced = _QueuedQuoteLlm([
      '{"en":"Wisdom that nobody wrote down, and so nobody can say who it '
          'belongs to.","zh":"无名的智慧。"}',
      '{"none":true}',
    ]);
    container.dispose();
    container = ProviderContainer(
      overrides: [
        settingsRepoProvider.overrideWithValue(settings),
        llmServiceProvider.overrideWithValue(unsourced),
      ],
    );
    await container.read(dailySentenceProvider.notifier).refresh();
    expect(container.read(dailySentenceProvider).value, isNull);
    expect(
      container.read(dailySentenceProvider.notifier).miss,
      DailySentenceMiss.failed,
    );
  });

  test('a slogan-length quote is refused and asked again', () async {
    final llm = _QueuedQuoteLlm([
      '{"en":"Be curious, not judgmental.","zh":"保持好奇，不要评判。",'
          '"author":"Ted Lasso","source":"Ted Lasso"}',
      '{"en":"$_longLine","zh":"一句完整的话。","author":"C","source":"D"}',
    ]);
    container.dispose();
    container = ProviderContainer(
      overrides: [
        settingsRepoProvider.overrideWithValue(settings),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    await settings.setString('dictionary.model', 'p/m');
    final s = await container.read(dailySentenceProvider.future);
    expect(s?.en, _longLine);
    expect(llm.prompts, hasLength(2));
  });

  test('switching off while it loads makes no model call', () async {
    final gated = _GatedSettings(db);
    final llm = _CountingSentenceLlm();
    container.dispose();
    container = ProviderContainer(
      overrides: [
        settingsRepoProvider.overrideWithValue(gated),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    await gated.setString('dictionary.model', 'p/m');
    // Hold build() at its cache read, past the on/off check.
    final gate = Completer<void>();
    gated
      ..heldKey = key
      ..gate = gate;
    container.listen(dailySentenceProvider, (_, _) {});
    await pumpEventQueue();
    await container.read(dailySentenceProvider.notifier).setEnabled(false);
    gate.complete();
    await pumpEventQueue(times: 50);

    expect(llm.calls, 0);
    expect(container.read(dailySentenceProvider).value, isNull);
  });

  test('switched off, the card does not roll over at midnight', () async {
    await settings.setString(
      key,
      jsonEncode({
        'day': today(),
        'sentence': {'en': 'Cached.', 'zh': '缓存。'},
      }),
    );
    container.listen(dailySentenceProvider, (_, _) {});
    expect((await container.read(dailySentenceProvider.future))?.en, 'Cached.');
    final notifier = container.read(dailySentenceProvider.notifier);
    await notifier.setEnabled(false);
    // Midnight passes with the app open.
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    DailySentenceController.now = () => tomorrow;
    addTearDown(() => DailySentenceController.now = DateTime.now);
    var loads = 0;
    container.listen(dailySentenceProvider, (_, next) {
      if (next.isLoading) loads++;
    });
    // The card calls this on every build.
    for (var i = 0; i < 5; i++) {
      await notifier.ensureFresh();
      await pumpEventQueue();
    }
    expect(loads, 0);
  });

  test('switched on, midnight reloads the card once', () async {
    await settings.setString(
      key,
      jsonEncode({
        'day': today(),
        'sentence': {'en': 'Cached.', 'zh': '缓存。'},
      }),
    );
    container.listen(dailySentenceProvider, (_, _) {});
    expect((await container.read(dailySentenceProvider.future))?.en, 'Cached.');
    final notifier = container.read(dailySentenceProvider.notifier);
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    DailySentenceController.now = () => tomorrow;
    addTearDown(() => DailySentenceController.now = DateTime.now);
    var loads = 0;
    container.listen(dailySentenceProvider, (_, next) {
      if (next.isLoading) loads++;
    });
    // No lookup model is set, so the reload finds nothing to show and never
    // records a new day: it must still reload only once.
    for (var i = 0; i < 5; i++) {
      await notifier.ensureFresh();
      await pumpEventQueue();
    }
    expect(loads, 1);
  });

  test('a sentence stored for TODAY is reused (no model call)', () async {
    // No lookup model is configured here, so if the cache were ignored the
    // controller would report noModel and return null.
    await settings.setString(
      key,
      jsonEncode({
        'day': today(),
        'sentence': {'en': 'Cached line.', 'zh': '缓存的句子。'},
      }),
    );

    final s = await container.read(dailySentenceProvider.future);
    expect(s, isNotNull, reason: 'today\'s cached sentence must be reused');
    expect(s!.en, 'Cached line.');
    expect(s.zh, '缓存的句子。');
  });

  test('a sentence stored for a DIFFERENT day is not reused', () async {
    await settings.setString(
      key,
      jsonEncode({
        'day': '1999-01-01', // stale local day
        'sentence': {'en': 'Yesterday.', 'zh': '昨天。'},
      }),
    );

    // Stale day → falls through to generation, which can't run without a
    // lookup model, so we get null (and the reason says why).
    final s = await container.read(dailySentenceProvider.future);
    expect(s, isNull);
    expect(
      container.read(dailySentenceProvider.notifier).miss,
      DailySentenceMiss.noModel,
      reason: 'a stale day must trigger regeneration, not silent reuse',
    );
  });

  test('with no lookup model set, the miss reason says so', () async {
    final s = await container.read(dailySentenceProvider.future);
    expect(s, isNull);
    expect(
      container.read(dailySentenceProvider.notifier).miss,
      DailySentenceMiss.noModel,
    );
  });

  test('a corrupt cached value is tolerated, not fatal', () async {
    await settings.setString(key, '{not json');
    final s = await container.read(dailySentenceProvider.future);
    expect(s, isNull); // falls through; no exception escapes
  });

  test(
    'empty reasoning output retries with provider-default reasoning',
    () async {
      final llm = _EmptyThenSentenceLlm();
      container.dispose();
      container = ProviderContainer(
        overrides: [
          settingsRepoProvider.overrideWithValue(settings),
          llmServiceProvider.overrideWithValue(llm),
        ],
      );
      await settings.setString('dictionary.model', 'p/m');

      final sentence = await container.read(dailySentenceProvider.future);

      expect(sentence?.en, _longLine);
      expect(llm.reasoning, [ReasoningEffort.minimal, null]);
    },
  );

  test('a stalled sentence request exits at the feature deadline', () async {
    final llm = _StalledSentenceLlm();
    container.dispose();
    container = ProviderContainer(
      overrides: [
        settingsRepoProvider.overrideWithValue(settings),
        llmServiceProvider.overrideWithValue(llm),
        dailySentenceAttemptTimeoutProvider.overrideWithValue(
          const Duration(milliseconds: 20),
        ),
      ],
    );
    await settings.setString('dictionary.model', 'p/m');

    final stopwatch = Stopwatch()..start();
    final sentence = await container.read(dailySentenceProvider.future);
    await llm.cancellation;

    expect(sentence, isNull);
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
    expect(llm.cancelled, isTrue);
  });

  test('a newer refresh supersedes the previous generation', () async {
    final llm = _SupersededSentenceLlm();
    container.dispose();
    container = ProviderContainer(
      overrides: [
        settingsRepoProvider.overrideWithValue(settings),
        llmServiceProvider.overrideWithValue(llm),
        dailySentenceAttemptTimeoutProvider.overrideWithValue(
          const Duration(milliseconds: 100),
        ),
      ],
    );
    await settings.setString('dictionary.model', 'p/m');
    final notifier = container.read(dailySentenceProvider.notifier);

    final first = notifier.refresh();
    await Future<void>.delayed(Duration.zero);
    await notifier.refresh();
    await first;
    await llm.firstCancellation;

    expect(container.read(dailySentenceProvider).value?.en, _longLine);
    expect(llm.firstCancelled, isTrue);
  });

  test('recent lookups persist, dedupe case-insensitively, and cap', () async {
    final recents = container.read(recentLookupsProvider.notifier);
    await recents.add('compose');
    await recents.add('Ripple');
    await recents.add('compose'); // same word, different case → moves to front
    expect(container.read(recentLookupsProvider), ['compose', 'Ripple']);

    // Persisted under its own key so a restart keeps them.
    final raw = await settings.getString('dictionary.recentLookups');
    expect(raw, isNotNull);
    expect((jsonDecode(raw!) as List).first, 'compose');

    for (var i = 0; i < 20; i++) {
      await recents.add('w$i');
    }
    expect(container.read(recentLookupsProvider).length, lessThanOrEqualTo(12));
  });

  group('sentence-of-the-day typography', () {
    Future<(double title, double sentence)> sizesAt(
      WidgetTester tester,
      double contentSize,
    ) async {
      await settings.setString('dictionary.model', 'p/m');
      await settings.setString(
        key,
        jsonEncode({
          'day': today(),
          'sentence': {'en': 'A sentence worth reading.', 'zh': '值得一读的句子。'},
        }),
      );

      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey(contentSize),
          overrides: [
            settingsRepoProvider.overrideWithValue(settings),
            uiTextSizeProvider.overrideWith(() => _FixedFontSize(contentSize)),
          ],
          child: MaterialApp(
            theme: AppTheme.light(themeSize: contentSize),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(body: ExplorePanel(onPick: _ignorePick)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final title = tester
          .widget<Text>(find.text('Sentence of the day'))
          .style!
          .fontSize!;
      final sentence = tester
          .widget<EditableText>(
            find
                .descendant(
                  of: find.byType(SelectableText),
                  matching: find.byType(EditableText),
                )
                .first,
          )
          .style
          .fontSize!;
      return (title, sentence);
    }

    testWidgets('both the title and sentence follow the app text size', (
      tester,
    ) async {
      final small = await sizesAt(tester, 12);
      final large = await sizesAt(tester, 20);

      expect(large.$1, greaterThan(small.$1), reason: 'card title');
      expect(large.$2, greaterThan(small.$2), reason: 'sentence text');
    });
  });

  testWidgets(
    'pending sentence shows progress-only book and a refresh-sized header Stop',
    (tester) async {
      final llm = _StalledSentenceLlm();
      container.dispose();
      container = ProviderContainer(
        overrides: [
          settingsRepoProvider.overrideWithValue(settings),
          llmServiceProvider.overrideWithValue(llm),
        ],
      );
      await tester.runAsync(
        () => settings.setString('dictionary.model', 'p/m'),
      );
      await tester.binding.setSurfaceSize(const Size(320, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 800),
              textScaler: TextScaler.linear(1.3),
            ),
            child: const ExplorePanel(onPick: _ignorePick),
          ),
          scaffold: true,
          theme: AppTheme.light(),
        ),
      );
      for (var i = 0; i < 8 && !llm.started; i++) {
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
      }
      expect(llm.started, isTrue);
      expect(tester.takeException(), isNull);
      expect(find.byType(CircleStopButton), findsOneWidget);
      expect(
        tester.widget<CircleStopButton>(find.byType(CircleStopButton)).diameter,
        28,
      );
      expect(findTooltip('New sentence'), findsNothing);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(ExplorePanel)),
      );
      expect(find.text(l10n.dictionaryDailySentenceLoading), findsNothing);
      final semantics = tester.ensureSemantics();
      await tester.pump();
      final bookSemantics = tester.getSemantics(find.byType(BookFlipLoader));
      expect(
        bookSemantics.label,
        contains(l10n.dictionaryDailySentenceLoading),
      );
      expect(bookSemantics.label, isNot(contains(l10n.actionStop)));
      expect(bookSemantics.flagsCollection.isButton, isFalse);
      semantics.dispose();
      expect(container.read(dailySentenceProvider).isLoading, isTrue);
      await tester.tap(find.byType(CircleStopButton));
      await tester.pump();
      await tester.runAsync(
        () => llm.cancellation.timeout(const Duration(seconds: 5)),
      );
      expect(llm.cancelled, isTrue);
      expect(
        container.read(dailySentenceProvider.notifier).miss,
        DailySentenceMiss.stopped,
      );
      await tester.pump();
      expect(find.byType(CircleStopButton), findsNothing);
      expect(findTooltip('New sentence'), findsOneWidget);
    },
  );

  testWidgets('the Chinese sits right under the quote, the author below it', (
    tester,
  ) async {
    await settings.setString('dictionary.model', 'p/m');
    await settings.setString(
      key,
      jsonEncode({
        'day': today(),
        'sentence': {
          'en': _longLine,
          'zh': '一句完整的话。',
          'author': 'An Author',
          'source': 'A Book',
        },
      }),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [settingsRepoProvider.overrideWithValue(settings)],
        child: const MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ExplorePanel(onPick: _ignorePick)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top('一句完整的话。'), greaterThan(top(_longLine)));
    expect(top('— An Author, A Book'), greaterThan(top('一句完整的话。')));
  });

  // XC-71 line 3: the switch's name was its label and again its tooltip on
  // one node, which iOS joins, so VoiceOver would likely say it twice.
  testWidgets('the sentence switch is named once, by its label, and keeps '
      'its tooltip', (tester) async {
    final semantics = tester.ensureSemantics();
    // The card shows with a model set; today's sentence is stored.
    await settings.setString('dictionary.model', 'p/m');
    await settings.setString(
      key,
      jsonEncode({
        'day': today(),
        'sentence': {'en': 'A sentence worth reading.', 'zh': '值得一读的句子。'},
      }),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [settingsRepoProvider.overrideWithValue(settings)],
        child: const MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ExplorePanel(onPick: _ignorePick)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final name = lookupAppLocalizations(
      const Locale('en'),
    ).dictionaryDailySentenceToggle;

    expect(
      tester.getSemantics(find.byType(AppSwitch)),
      isSemantics(label: name, tooltip: '', hasToggledState: true),
    );
    expect(findTooltip(name), findsOneWidget);
    semantics.dispose();
  });

  // Switching off after a failed fetch, or after a Stop with no earlier
  // sentence, left the card as it was: the switch drawn on, the error and a
  // Retry that does nothing, or "Stopped". It shows Off at once (owner,
  // 2026-11-28, TOOLS-51.3 A).
  group('TOOLS-51.3 A: switched off, the card shows Off at once', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      Future<AppLocalizations> pumpPanel(
        WidgetTester tester,
        LlmService llm,
      ) async {
        container.dispose();
        container = ProviderContainer(
          overrides: [
            settingsRepoProvider.overrideWithValue(settings),
            llmServiceProvider.overrideWithValue(llm),
          ],
        );
        await tester.runAsync(
          () => settings.setString('dictionary.model', 'p/m'),
        );
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const ExplorePanel(onPick: _ignorePick),
            scaffold: true,
            locale: locale,
          ),
        );
        return AppLocalizations.delegate.load(locale);
      }

      bool switchDrawnOn(WidgetTester tester) =>
          tester.widget<AppSwitch>(find.byType(AppSwitch)).value;

      Future<void> tapSwitch(WidgetTester tester) async {
        await tester.tap(find.byType(AppSwitch));
        for (var i = 0; i < 8; i++) {
          await tester.runAsync(pumpEventQueue);
          await tester.pump();
        }
      }

      testWidgets('after a failed fetch, ${locale.languageCode}', (
        tester,
      ) async {
        final llm = _FailingSentenceLlm();
        final l10n = await pumpPanel(tester, llm);
        for (
          var i = 0;
          i < 20 && find.byType(SharedErrorPanel).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(pumpEventQueue);
          await tester.pump();
        }
        expect(find.byType(SharedErrorPanel), findsOneWidget);
        expect(find.text(l10n.actionRetry), findsOneWidget);
        expect(switchDrawnOn(tester), isTrue);

        await tapSwitch(tester);
        expect(switchDrawnOn(tester), isFalse);
        expect(find.text(l10n.dictionaryDailySentenceOff), findsOneWidget);
        expect(
          l10n.dictionaryDailySentenceOff,
          locale.languageCode == 'en'
              ? 'Off. Turn it on to get a new sentence each day.'
              : '已关闭。开启后每天获取新的一句。',
        );
        expect(find.byType(SharedErrorPanel), findsNothing);
        expect(find.text(l10n.actionRetry), findsNothing);
        expect(findTooltip(l10n.dictionaryDailySentenceRefresh), findsNothing);
        expect(llm.calls, 1);
        // Built again later (a theme change), it still says Off.
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const ExplorePanel(onPick: _ignorePick),
            scaffold: true,
            locale: locale,
            theme: AppTheme.dark(),
          ),
        );
        await tester.pump();
        expect(find.text(l10n.dictionaryDailySentenceOff), findsOneWidget);
        expect(find.byType(SharedErrorPanel), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('after a Stop with no earlier sentence, '
          '${locale.languageCode}', (tester) async {
        final llm = _StalledSentenceLlm();
        final l10n = await pumpPanel(tester, llm);
        for (var i = 0; i < 8 && !llm.started; i++) {
          await tester.runAsync(pumpEventQueue);
          await tester.pump();
        }
        expect(llm.started, isTrue);
        await tester.tap(find.byType(CircleStopButton));
        await tester.pump();
        await tester.runAsync(
          () => llm.cancellation.timeout(const Duration(seconds: 5)),
        );
        await tester.pump();
        expect(find.text(l10n.toolsScribeStopped), findsOneWidget);
        expect(switchDrawnOn(tester), isTrue);

        await tapSwitch(tester);
        expect(switchDrawnOn(tester), isFalse);
        expect(find.text(l10n.dictionaryDailySentenceOff), findsOneWidget);
        expect(find.text(l10n.toolsScribeStopped), findsNothing);
        expect(findTooltip(l10n.dictionaryDailySentenceRefresh), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    }
  });
}

/// Real settings, except the next read of [heldKey] waits for [gate].
class _GatedSettings extends SettingsRepo {
  _GatedSettings(super.db);
  String? heldKey;
  Completer<void>? gate;

  @override
  Future<String?> getString(String key) async {
    if (key == heldKey && gate != null) {
      final g = gate!;
      gate = null;
      await g.future;
    }
    return super.getString(key);
  }
}

class _CountingSentenceLlm implements LlmService {
  int calls = 0;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    calls++;
    yield const TextDelta(
      '{"en":"$_longLine","zh":"一句话。","author":"An Author","source":"A Book"}',
    );
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A model that is offline: every request fails with a network error.
class _FailingSentenceLlm implements LlmService {
  int calls = 0;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    calls++;
    yield const StreamError(LlmError(LlmErrorKind.network, 'offline'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _EmptyThenSentenceLlm implements LlmService {
  int calls = 0;
  final List<ReasoningEffort?> reasoning = [];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    calls++;
    reasoning.add(req.reasoning);
    if (calls == 1) {
      yield const StreamDone(FinishReason.length);
      return;
    }
    yield const TextDelta(
      '{"en":"$_longLine","zh":"有思想的句子。",'
      '"author":"An Author","source":"A Book"}',
    );
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StalledSentenceLlm implements LlmService {
  bool cancelled = false;
  bool started = false;
  final Completer<void> _cancellation = Completer<void>();

  Future<void> get cancellation => _cancellation.future;

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    final stream = StreamController<LlmStreamEvent>(
      onListen: () => started = true,
    );
    if (cancel != null) {
      unawaited(
        cancel.dioToken.whenCancel.then((_) {
          cancelled = true;
          if (!_cancellation.isCompleted) _cancellation.complete();
          unawaited(stream.close());
        }),
      );
    }
    return stream.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SupersededSentenceLlm implements LlmService {
  int calls = 0;
  bool firstCancelled = false;
  final Completer<void> _firstCancellation = Completer<void>();

  Future<void> get firstCancellation => _firstCancellation.future;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    calls++;
    if (calls == 1) {
      while (cancel?.isCancelled != true) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      firstCancelled = true;
      _firstCancellation.complete();
      return;
    }
    yield const TextDelta(
      '{"en":"$_longLine","zh":"最新的句子。",'
      '"author":"An Author","source":"A Book"}',
    );
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Answers each request with the next reply in [replies], and records the
/// prompts it was given.
class _QueuedQuoteLlm implements LlmService {
  _QueuedQuoteLlm(this.replies);
  final List<String> replies;
  final prompts = <String>[];
  var _next = 0;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    prompts.add(
      req.messages.last.parts.whereType<TextPart>().map((p) => p.text).join(),
    );
    final reply = replies[_next.clamp(0, replies.length - 1)];
    _next++;
    yield TextDelta(reply);
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _ignorePick(String _) {}

/// A quotation long enough to pass the length rule.
const _longLine =
    'A line long enough to hold a whole thought, the kind worth keeping for '
    'the day.';

/// A line already shown, long enough that only the repeat check refuses it.
const _shownBefore =
    'Shown before, last month, and long enough to count as a real thought.';

class _FixedFontSize extends UiTextSizeNotifier {
  _FixedFontSize(this.size);

  final double size;

  @override
  double build() => size;
}
