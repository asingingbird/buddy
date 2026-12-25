import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Translating a text card again keeps the translation it had until the
/// run's first words arrive: a run that fails, finds no model, is stopped or
/// is cut off by the app's end before them leaves the translation as it was,
/// a failure's red line above it and a Stop leaving no Stopped mark; words
/// that arrive replace it (owner, 2026-11-28, TR-01 A). A run cut at the
/// output limit or the safety filter before them shows its cut-off line as
/// a failure's, the card saved as it was (owner, 2026-11-29, TR01-READINGS
/// B). A reply that ends as it should with no words is a failure too:
/// "Translation failed." above the translation kept (owner, 2026-11-30,
/// TR-54.9 A).

class _Model extends TranslateModelRefNotifier {
  _Model(this.model);
  final String? model;
  @override
  String? build() => model;
}

class _Chat extends ChatController {
  _Chat(this.model);
  final String? model;
  @override
  ChatState build() => ChatState(modelRef: model);
}

class _Seeded extends TranslateController {
  _Seeded(this.seed);
  final TranslateState seed;
  @override
  TranslateState build() {
    super.build();
    return seed;
  }
}

/// A model whose reply the test picks; [held] holds a reply open until the
/// test sends its events.
class _Llm implements LlmService {
  _Llm(this.reply);
  Stream<LlmStreamEvent> Function() reply;
  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) =>
      reply();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Stream<LlmStreamEvent> _offline() async* {
  yield const StreamError(LlmError(LlmErrorKind.network, 'offline'));
}

Stream<LlmStreamEvent> _never() async* {
  await Completer<void>().future;
}

const _done = TranslationEntry(
  id: 'a',
  source: 'Where is the station?',
  translation: '车站在哪里？',
  translationLanguage: TranslateLang.zh,
  phase: TranslatePhase.done,
  order: 10,
);

/// A translation cut at the output limit.
const _cut = TranslationEntry(
  id: 'a',
  source: 'Where is the station?',
  translation: '车站',
  translationLanguage: TranslateLang.zh,
  phase: TranslatePhase.error,
  finishReason: FinishReason.length,
  order: 10,
);

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _Llm llm;

  ProviderContainer make({
    String? model = 'p/m',
    TranslationEntry card = _done,
    AppLocalizations? l10n,
  }) => ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      if (l10n != null) appLocalizationsProvider.overrideWithValue(l10n),
      llmServiceProvider.overrideWithValue(llm),
      translateModelRefProvider.overrideWith(() => _Model(model)),
      chatControllerProvider.overrideWith(() => _Chat(model)),
      ocrReadinessProvider.overrideWithValue(
        const AsyncData(ModelReadinessState.checking()),
      ),
      translateControllerProvider.overrideWith(
        () => _Seeded(
          TranslateState(
            entries: [
              card,
              const TranslationEntry(id: 'blank'),
            ],
            imageEntries: const [],
            target: TranslateLang.zh,
          ),
        ),
      ),
    ],
  );

  TranslationEntry card() => container
      .read(translateControllerProvider)
      .entries
      .firstWhere((e) => e.id == 'a');

  Future<Map<String, dynamic>> saved() async {
    final raw = await container
        .read(settingsRepoProvider)
        .getString('translate.history');
    final rows = (jsonDecode(raw!) as List).cast<Map<String, dynamic>>();
    return rows.firstWhere((r) => r['id'] == 'a');
  }

  group('controller', () {
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      llm = _Llm(_offline);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    Future<TranslateController> start({String? model = 'p/m'}) async {
      container = make(model: model);
      final ctl = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      return ctl;
    }

    test('a failed run keeps the translation, its error shown and not '
        'saved', () async {
      final ctl = await start();
      await ctl.translate('a');
      await pumpEventQueue();
      expect(card().translation, '车站在哪里？');
      expect(card().translationLanguage, TranslateLang.zh);
      expect(card().phase, TranslatePhase.error);
      expect(card().error, AppLocalizationsEn().errorNetwork);
      expect(card().stopped, isFalse);
      final row = await saved();
      expect(row['tgt'], '车站在哪里？');
      expect(row['stopped'], isNull);
    });

    test('a run that finds no model keeps it', () async {
      final ctl = await start(model: null);
      await ctl.translate('a');
      await pumpEventQueue();
      expect(card().translation, '车站在哪里？');
      expect(card().phase, TranslatePhase.error);
      expect(card().error, AppLocalizationsEn().toolErrorNoModel);
      expect((await saved())['tgt'], '车站在哪里？');
    });

    test('while it waits for words the card shows its translation and is '
        'saved as it was, so the app ending then keeps it', () async {
      llm.reply = _never;
      final ctl = await start();
      unawaited(ctl.translate('a'));
      await pumpEventQueue();
      expect(card().phase, TranslatePhase.working);
      expect(card().translation, '车站在哪里？');
      final row = await saved();
      expect(row['tgt'], '车站在哪里？');
      expect(row['stopped'], isNull, reason: 'not saved as Stopped');
      expect(row['language'], 'zh');
      ctl.cancelText('a');
    });

    test('a Stop before any word leaves the card as it was, with no '
        'Stopped mark', () async {
      llm.reply = _never;
      final ctl = await start();
      unawaited(ctl.translate('a'));
      await pumpEventQueue();
      ctl.cancelText('a');
      await pumpEventQueue();
      expect(card().translation, '车站在哪里？');
      expect(card().phase, TranslatePhase.done);
      expect(card().stopped, isFalse);
      final row = await saved();
      expect(row['tgt'], '车站在哪里？');
      expect(row['stopped'], isNull);
    });

    test('a Stop after words keeps those words, marked Stopped, as '
        'before', () async {
      final reply = StreamController<LlmStreamEvent>();
      llm.reply = () => reply.stream;
      final ctl = await start();
      unawaited(ctl.translate('a'));
      await pumpEventQueue();
      reply.add(const TextDelta('火车站'));
      await pumpEventQueue();
      expect(card().translation, '火车站', reason: 'the words replace it');
      ctl.cancelText('a');
      await pumpEventQueue();
      expect(card().translation, '火车站');
      expect(card().stopped, isTrue);
      expect((await saved())['stopped'], isTrue);
      await reply.close();
    });

    // TR-54 line 8: words the reply brought before it failed stay, the
    // failure's red line above them, not marked Stopped.
    test('a failure after words keeps those words, its error shown, not '
        'Stopped, and saved', () async {
      final reply = StreamController<LlmStreamEvent>();
      llm.reply = () => reply.stream;
      final ctl = await start();
      final run = ctl.translate('a');
      await pumpEventQueue();
      reply.add(const TextDelta('火车站'));
      await pumpEventQueue();
      expect(card().translation, '火车站', reason: 'the words replace it');
      reply.add(const StreamError(LlmError(LlmErrorKind.network, 'offline')));
      await reply.close();
      await run;
      await pumpEventQueue();
      expect(card().translation, '火车站');
      expect(card().phase, TranslatePhase.error);
      expect(card().error, AppLocalizationsEn().errorNetwork);
      expect(card().stopped, isFalse);
      final row = await saved();
      expect(row['tgt'], '火车站');
      expect(row['stopped'], isNull);
    });

    test('spaces are not words: they replace nothing', () async {
      final reply = StreamController<LlmStreamEvent>();
      llm.reply = () => reply.stream;
      final ctl = await start();
      unawaited(ctl.translate('a'));
      await pumpEventQueue();
      reply.add(const TextDelta('\n '));
      await pumpEventQueue();
      expect(card().translation, '车站在哪里？');
      reply.add(const TextDelta('火车站在哪？'));
      reply.add(const StreamDone(FinishReason.stop));
      await reply.close();
      await pumpEventQueue();
      expect(card().translation, '\n 火车站在哪？');
      expect(card().phase, TranslatePhase.done);
    });

    test('✕ on the source and Undo of a delete before any word keep the '
        'translation, unmarked', () async {
      llm.reply = _never;
      final ctl = await start();
      unawaited(ctl.translate('a'));
      await pumpEventQueue();
      ctl.clearEntry('a');
      await pumpEventQueue();
      expect(card().source, isEmpty);
      expect(card().translation, '车站在哪里？');
      expect(card().stopped, isFalse);

      ctl.setSourceText('a', 'Where is the station?');
      unawaited(ctl.translate('a'));
      await pumpEventQueue();
      ctl.deleteEntry('a');
      await pumpEventQueue();
      // A save while its Undo is offered writes the card Undo brings back.
      ctl.clearTranslation('blank');
      await pumpEventQueue();
      final row = await saved();
      expect(row['tgt'], '车站在哪里？', reason: 'Undo brings this back');
      expect(row['stopped'], isNull);
    });

    test('a translation cut at the limit, run again and failed, keeps its '
        'cut-off reason for after a restart', () async {
      container = make(card: _cut);
      final ctl = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      await ctl.translate('a');
      await pumpEventQueue();
      expect(card().translation, '车站');
      expect(card().error, AppLocalizationsEn().errorNetwork);
      expect(card().finishReason, FinishReason.length);
      final row = await saved();
      expect(row['tgt'], '车站');
      expect(row['finishReason'], 'length');
    });

    test('no model over a translation cut at the limit keeps its cut-off '
        'reason', () async {
      container = make(model: null, card: _cut);
      final ctl = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      await ctl.translate('a');
      await pumpEventQueue();
      expect(card().translation, '车站');
      expect(card().error, AppLocalizationsEn().toolErrorNoModel);
      expect(card().finishReason, FinishReason.length);
      expect((await saved())['finishReason'], 'length');
    });

    // The owner's TR-54.9 A (2026-11-30): a reply that ends as it should
    // with no words failed: "Translation failed." stands above the
    // translation kept, or alone on a first run, and the card is saved as
    // it was before the run.
    for (final (name, l10n) in [
      ('en', AppLocalizationsEn()),
      ('zh', AppLocalizationsZh()),
    ]) {
      test('$name: a reply with no words keeps the translation, "Translation '
          'failed." above it, saved as it was', () async {
        llm.reply = () => Stream.value(const StreamDone(FinishReason.stop));
        container = make(l10n: l10n);
        final ctl = container.read(translateControllerProvider.notifier);
        await pumpEventQueue();
        await ctl.translate('a');
        await pumpEventQueue();
        expect(card().translation, '车站在哪里？');
        expect(card().phase, TranslatePhase.error);
        expect(card().error, l10n.translateErrorFailed);
        expect(card().stopped, isFalse);
        final row = await saved();
        expect(row['tgt'], '车站在哪里？');
        expect(row['language'], 'zh');
        expect(row['finishReason'], isNull);
        expect(row['stopped'], isNull);
      });
    }

    test('a first run whose reply has no words shows "Translation failed." '
        'alone, saved as before the run', () async {
      llm.reply = () => Stream.value(const StreamDone(FinishReason.stop));
      container = make(
        card: const TranslationEntry(
          id: 'a',
          source: 'Where is the station?',
          order: 10,
        ),
      );
      final ctl = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      await ctl.translate('a');
      await pumpEventQueue();
      expect(card().translation, isEmpty);
      expect(card().phase, TranslatePhase.error);
      expect(card().error, AppLocalizationsEn().translateErrorFailed);
      final row = await saved();
      expect(row['tgt'], isEmpty);
      expect(row['finishReason'], isNull);
    });

    test('over a translation cut at the limit, a reply with no words shows '
        '"Translation failed." in place of its line, the limit kept for '
        'after a restart', () async {
      llm.reply = () => Stream.value(const StreamDone(FinishReason.stop));
      container = make(card: _cut);
      final ctl = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      await ctl.translate('a');
      await pumpEventQueue();
      expect(card().translation, '车站');
      expect(card().error, AppLocalizationsEn().translateErrorFailed);
      expect(card().finishReason, FinishReason.length);
      expect((await saved())['finishReason'], 'length');
    });

    // Over a translation, a run cut with no words shows its cut-off line
    // as a failure's: until Buddy is left, the card saved as it was before
    // the run (owner, 2026-11-29, TR01-READINGS B).
    for (final (name, done, line) in [
      (
        'thinking used the limit',
        const StreamDone(FinishReason.length, thinkingUsedOutputLimit: true),
        AppLocalizationsEn().chatThinkingUsedOutputLimit,
      ),
      (
        'at the limit',
        const StreamDone(FinishReason.length),
        AppLocalizationsEn().chatReplyLimit,
      ),
      (
        'at the safety filter',
        const StreamDone(FinishReason.contentFilter),
        AppLocalizationsEn().chatReplySafety,
      ),
    ]) {
      test('a run cut ($name) with no words keeps the translation and its '
          'Stopped mark under the cut-off line, saved as before the '
          'run', () async {
        llm.reply = () => Stream.value(done);
        container = make(
          card: const TranslationEntry(
            id: 'a',
            source: 'Where is the station?',
            translation: '车站',
            translationLanguage: TranslateLang.zh,
            stopped: true,
            order: 10,
          ),
        );
        final ctl = container.read(translateControllerProvider.notifier);
        await pumpEventQueue();
        await ctl.translate('a');
        await pumpEventQueue();
        expect(card().translation, '车站');
        expect(card().stopped, isTrue);
        expect(card().phase, TranslatePhase.error);
        expect(card().error, line);
        final row = await saved();
        expect(row['tgt'], '车站');
        expect(row['language'], 'zh');
        expect(row['stopped'], isTrue);
        expect(row['finishReason'], isNull);
        expect(row['thinkingLimit'], isNull);
      });
    }

    test('a run cut at the safety filter with no words over a translation '
        "cut at the limit shows its line, saved with the limit's", () async {
      llm.reply = () =>
          Stream.value(const StreamDone(FinishReason.contentFilter));
      container = make(card: _cut);
      final ctl = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      await ctl.translate('a');
      await pumpEventQueue();
      expect(card().translation, '车站');
      expect(card().error, AppLocalizationsEn().chatReplySafety);
      expect(card().finishReason, FinishReason.length);
      final row = await saved();
      expect(row['tgt'], '车站');
      expect(row['finishReason'], 'length');
    });

    test('a card with no translation cut at the limit with no words saves '
        'its line', () async {
      llm.reply = () => Stream.value(
        const StreamDone(FinishReason.length, thinkingUsedOutputLimit: true),
      );
      container = make(
        card: const TranslationEntry(
          id: 'a',
          source: 'Where is the station?',
          order: 10,
        ),
      );
      final ctl = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      await ctl.translate('a');
      await pumpEventQueue();
      expect(card().phase, TranslatePhase.error);
      expect(card().finishReason, FinishReason.length);
      expect(card().thinkingUsedOutputLimit, isTrue);
      final row = await saved();
      expect(row['finishReason'], 'length');
      expect(row['thinkingLimit'], isTrue);
    });

    test('a first run stopped before a word leaves the card with no '
        'Stopped mark', () async {
      llm.reply = _never;
      container = make(
        card: const TranslationEntry(id: 'a', source: 'Hello', order: 10),
      );
      final ctl = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      unawaited(ctl.translate('a'));
      await pumpEventQueue();
      ctl.cancelText('a');
      await pumpEventQueue();
      expect(card().translation, isEmpty);
      expect(card().stopped, isFalse);
      expect((await saved())['stopped'], isNull);
    });
  });

  group('screen', () {
    // The owner's XC-73.5 A (2026-11-30): the translation's Read is greyed
    // while the card translates, a re-run keeping its translation until its
    // first words included, and reads once the run is over.
    testWidgets('Read is greyed while the card translates and reads once '
        'the run is over', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      db = AppDatabase(NativeDatabase.memory());
      final reply = StreamController<LlmStreamEvent>();
      llm = _Llm(() => reply.stream);
      container = make(l10n: AppLocalizationsEn());
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        container.dispose();
        await tester.runAsync(db.close);
      });
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final inCard = find.byKey(const ValueKey(('translate.card', 'a')));
      IconButton read() => tester.widget<IconButton>(
        find
            .ancestor(
              of: find.descendant(
                of: inCard,
                matching: findTooltip(AppLocalizationsEn().voiceReadAloudStart),
              ),
              matching: find.byType(IconButton),
            )
            .first,
      );
      expect(read().onPressed, isNotNull);
      final readAt = tester.getCenter(find.byWidget(read()));
      await tester.tap(
        find.descendant(
          of: inCard,
          matching: findTooltip(AppLocalizationsEn().navTranslate),
        ),
      );
      await tester.pump();
      expect(card().phase, TranslatePhase.working);
      expect(
        read().onPressed,
        isNull,
        reason: 'greyed while the translation kept waits for new words',
      );
      expect(tester.getCenter(find.byWidget(read())), readAt);
      reply.add(const TextDelta('火车站'));
      await tester.pump();
      expect(read().onPressed, isNull, reason: 'greyed while words arrive');
      reply.add(const StreamDone(FinishReason.stop));
      await reply.close();
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(card().phase, TranslatePhase.done);
      expect(read().onPressed, isNotNull);
      expect(tester.getCenter(find.byWidget(read())), readAt);
    });

    testWidgets("a failure's line shows over a kept translation cut at the "
        "limit, in place of the limit's line", (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      db = AppDatabase(NativeDatabase.memory());
      llm = _Llm(_offline);
      container = make(card: _cut, l10n: AppLocalizationsEn());
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        container.dispose();
        await tester.runAsync(db.close);
      });
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final inCard = find.byKey(const ValueKey(('translate.card', 'a')));
      expect(
        find.descendant(
          of: inCard,
          matching: find.text(AppLocalizationsEn().chatReplyLimit),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(
          of: inCard,
          matching: findTooltip(AppLocalizationsEn().navTranslate),
        ),
      );
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
        find.descendant(
          of: inCard,
          matching: find.text(AppLocalizationsEn().errorNetwork),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: inCard,
          matching: find.text(AppLocalizationsEn().chatReplyLimit),
        ),
        findsNothing,
      );
      expect(find.descendant(of: inCard, matching: find.text('车站')), findsOne);
    });

    for (final (name, locale, error) in [
      ('en', const Locale('en'), AppLocalizationsEn().errorNetwork),
      ('zh', const Locale('zh'), AppLocalizationsZh().errorNetwork),
    ]) {
      testWidgets('$name: after a failed run the error line stands above the '
          'translation kept', (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        db = AppDatabase(NativeDatabase.memory());
        llm = _Llm(_offline);
        container = make(
          l10n: name == 'en' ? AppLocalizationsEn() : AppLocalizationsZh(),
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          container.dispose();
          await tester.runAsync(db.close);
        });
        await tester.pumpWidget(
          l10nProviderHost(container, const TranslateScreen(), locale: locale),
        );
        await tester.pump(const Duration(milliseconds: 50));
        final inCard = find.byKey(const ValueKey(('translate.card', 'a')));
        final translateTip = name == 'en'
            ? AppLocalizationsEn().navTranslate
            : AppLocalizationsZh().navTranslate;
        await tester.tap(
          find.descendant(of: inCard, matching: findTooltip(translateTip)),
        );
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        final line = find.descendant(of: inCard, matching: find.text(error));
        final kept = find.descendant(of: inCard, matching: find.text('车站在哪里？'));
        expect(line, findsOneWidget);
        expect(kept, findsOneWidget);
        expect(
          tester.getRect(line).bottom,
          lessThanOrEqualTo(tester.getRect(kept).top),
        );
      });
    }

    // The owner's TR-54.9 A (2026-11-30).
    for (final (name, locale, l10n) in [
      ('en', const Locale('en'), AppLocalizationsEn()),
      ('zh', const Locale('zh'), AppLocalizationsZh()),
    ]) {
      testWidgets('$name: after a reply with no words "Translation failed." '
          'stands above the translation kept', (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        db = AppDatabase(NativeDatabase.memory());
        llm = _Llm(() => Stream.value(const StreamDone(FinishReason.stop)));
        container = make(l10n: l10n);
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          container.dispose();
          await tester.runAsync(db.close);
        });
        await tester.pumpWidget(
          l10nProviderHost(container, const TranslateScreen(), locale: locale),
        );
        await tester.pump(const Duration(milliseconds: 50));
        final inCard = find.byKey(const ValueKey(('translate.card', 'a')));
        await tester.tap(
          find.descendant(of: inCard, matching: findTooltip(l10n.navTranslate)),
        );
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        final line = find.descendant(
          of: inCard,
          matching: find.text(l10n.translateErrorFailed),
        );
        final kept = find.descendant(of: inCard, matching: find.text('车站在哪里？'));
        expect(line, findsOneWidget);
        expect(kept, findsOneWidget);
        expect(
          tester.getRect(line).bottom,
          lessThanOrEqualTo(tester.getRect(kept).top),
        );
        expect(
          tester.widget<Text>(line).style?.color,
          Theme.of(tester.element(line)).colorScheme.error,
        );
      });
    }
  });
}
