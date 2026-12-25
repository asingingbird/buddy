import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// TR-51 (twenty-fourth review; a UI change with no decision, on the owner's
/// TR-51 card): Lookup's AI answer stopped at the output limit or by the
/// safety filter shows the cut-off line the other tools show, under it; with
/// no words, that line is the error. An answer that ended as it should shows
/// none.

/// Answers Lookup's AI fallback with [words], then [done].
class _Llm extends Fake implements LlmService {
  _Llm(this.words, this.done);
  final String words;
  final StreamDone done;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    if (words.isNotEmpty) yield TextDelta(words);
    yield done;
  }
}

/// Youdao with no entry, so every lookup goes to the AI fallback.
class _NoYoudao extends Fake implements YoudaoDictionaryService {
  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      null;
}

class _LookupModel extends DictionaryModelNotifier {
  @override
  String? build() => 'p/m';
}

class _Lookup extends DictionaryController {
  _Lookup(this.fixed);
  final DictState fixed;
  @override
  DictState build() {
    super.build();
    return fixed;
  }
}

const _answer = '**Meaning:**\nA tube with mirrors and coloured glass.';

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  final en = AppLocalizationsEn();
  final zh = AppLocalizationsZh();

  Future<DictState> lookUp(
    String words,
    StreamDone done, {
    AppLocalizations? l10n,
  }) async {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(_Llm(words, done)),
        youdaoDictionaryServiceProvider.overrideWithValue(_NoYoudao()),
        dictionaryModelProvider.overrideWith(_LookupModel.new),
        appLocalizationsProvider.overrideWithValue(l10n ?? en),
      ],
    );
    addTearDown(c.dispose);
    await c.read(dictionaryControllerProvider.notifier).lookup('kaleidoscope');
    await pumpEventQueue(times: 20);
    return c.read(dictionaryControllerProvider);
  }

  group('the AI answer', () {
    for (final (name, done, line) in [
      (
        'at the limit',
        const StreamDone(FinishReason.length),
        en.chatReplyLimit,
      ),
      (
        'at the safety filter',
        const StreamDone(FinishReason.contentFilter),
        en.chatReplySafety,
      ),
    ]) {
      test('cut $name keeps its words and its reason', () async {
        final s = await lookUp(_answer, done);
        expect(s.phase, DictPhase.done);
        expect(s.markdown, contains('A tube with mirrors'));
        expect(s.finishReason, done.reason);
        expect(
          cutOffReplyTextFor(en, s),
          line,
          reason: 'the line the screen shows',
        );
      });

      test('cut $name with no words has its line as the error', () async {
        final s = await lookUp('', done);
        expect(s.phase, DictPhase.error);
        expect(s.error, line);
      });
    }

    test('thinking that used the limit before any word says so', () async {
      final s = await lookUp(
        '',
        const StreamDone(FinishReason.length, thinkingUsedOutputLimit: true),
      );
      expect(s.error, en.chatThinkingUsedOutputLimit);
    });

    test('an answer that ended as it should has no reason', () async {
      final s = await lookUp(_answer, const StreamDone(FinishReason.stop));
      expect(s.phase, DictPhase.done);
      expect(s.finishReason, isNull);
      final none = await lookUp('', const StreamDone(FinishReason.stop));
      expect(none.error, en.dictionaryErrorNoOutput);
    });
  });

  for (final (name, locale, l10n) in [
    ('en', const Locale('en'), en),
    ('zh', const Locale('zh'), zh),
  ]) {
    for (final (reason, line) in [
      (FinishReason.length, l10n.chatReplyLimit),
      (FinishReason.contentFilter, l10n.chatReplySafety),
    ]) {
      testWidgets('$name: an answer cut ($reason) shows its line under it', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            dictionaryControllerProvider.overrideWith(
              () => _Lookup(
                DictState(
                  phase: DictPhase.done,
                  word: 'kaleidoscope',
                  source: DictSource.ai,
                  markdown: _answer,
                  finishReason: reason,
                ),
              ),
            ),
          ],
        );
        addTearDown(c.dispose);
        await tester.pumpWidget(
          l10nProviderHost(c, const DictionaryScreen(), locale: locale),
        );
        await tester.pumpAndSettle();
        final cut = find.text(line);
        expect(cut, findsOneWidget);
        final answer = find.textContaining('A tube with mirrors');
        expect(
          tester.getRect(cut).top,
          greaterThan(tester.getRect(answer.first).bottom),
        );
        expect(
          tester.widget<Text>(cut).style?.color,
          Theme.of(tester.element(cut)).colorScheme.error,
        );
      });
    }

    testWidgets('$name: an answer that ended as it should shows no line', (
      tester,
    ) async {
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          dictionaryControllerProvider.overrideWith(
            () => _Lookup(
              const DictState(
                phase: DictPhase.done,
                word: 'kaleidoscope',
                source: DictSource.ai,
                markdown: _answer,
              ),
            ),
          ),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        l10nProviderHost(c, const DictionaryScreen(), locale: locale),
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.chatReplyLimit), findsNothing);
      expect(find.text(l10n.chatReplySafety), findsNothing);
    });
  }
}

/// The cut-off line Lookup's screen shows for [s].
String? cutOffReplyTextFor(AppLocalizations l10n, DictState s) =>
    cutOffReplyText(
      l10n,
      s.finishReason,
      thinkingUsedOutputLimit: s.thinkingUsedOutputLimit,
    );
