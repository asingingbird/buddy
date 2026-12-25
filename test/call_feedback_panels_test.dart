import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/domain/llm/llm_error.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_correction_service.dart'
    show GrammarAlternative;
import 'package:buddy/features/call/call_grammar_storage.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_voices.dart' show kCallLanguageAuto;
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// What the learner actually sees when they open a turn's feedback.
///
/// Driven through the real bubble, because the two behaviours here are about
/// rendering: whether a panel opens at all, and what is inside it.
void main() {
  Future<void> pump(
    WidgetTester tester,
    CallTurn turn, {
    String locale = 'en',
    String language = 'en',
    Size size = const Size(1200, 2400),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // The bubble reads the UI font-size setting, which opens the real database.
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          locale: Locale(locale),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: CallBubble(turn: turn, language: language),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    'persisted grammar failures rerender on locale switch and retain legacy diagnostics',
    (tester) async {
      final locale = ValueNotifier(const Locale('en'));
      addTearDown(locale.dispose);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final stored = encodeGrammarState(
        CallTurn(
          id: 'failed',
          role: Role.user,
          text: 'Hello',
          grammarFailed: true,
          grammarError: storeError(
            const LlmError(
              LlmErrorKind.authInvalid,
              'raw authentication detail',
            ),
          ),
        ),
      );
      final restored = decodeGrammarState(stored);
      final turns = [
        CallTurn(
          id: 'failed',
          role: Role.user,
          text: 'Hello',
          grammarFailed: restored.failed,
          grammarError: restored.error,
        ),
        const CallTurn(
          id: 'interrupted',
          role: Role.user,
          text: 'Wait',
          grammarFailed: true,
          grammarError: 'call.grammar:interrupted',
        ),
        const CallTurn(
          id: 'legacy',
          role: Role.user,
          text: 'Old',
          grammarFailed: true,
          grammarError: 'Legacy provider diagnostic 42',
        ),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: ValueListenableBuilder<Locale>(
            valueListenable: locale,
            builder: (context, value, child) => MaterialApp(
              locale: value,
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: SingleChildScrollView(
                  child: Column(
                    children: [
                      for (final turn in turns)
                        CallBubble(key: ValueKey(turn.id), turn: turn),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Finder tooltip(String text) => find.byWidgetPredicate(
        (widget) => widget is Tooltip && widget.message == text,
      );
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      expect(tooltip(en.errorAuth), findsOneWidget);
      expect(tooltip(en.callGrammarInterrupted), findsOneWidget);
      expect(tooltip('Legacy provider diagnostic 42'), findsOneWidget);
      locale.value = const Locale('zh');
      await tester.pumpAndSettle();
      final zh = await AppLocalizations.delegate.load(const Locale('zh'));
      expect(tooltip(zh.errorAuth), findsOneWidget);
      expect(tooltip(zh.callGrammarInterrupted), findsOneWidget);
      expect(tooltip(en.errorAuth), findsNothing);
      expect(tooltip('Legacy provider diagnostic 42'), findsOneWidget);
    },
  );

  testWidgets(
    'Chinese interrupted grammar check has a failed chip and retry hint',
    (tester) async {
      await pump(
        tester,
        const CallTurn(
          id: 'interrupted',
          role: Role.user,
          text: 'Hello',
          grammarFailed: true,
          grammarError: '点击重试。',
        ),
        locale: 'zh',
      );
      expect(find.text('语法检查失败'), findsOneWidget);
      expect(find.text('语法: 连接失败'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is Tooltip && widget.message == '点击重试。',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('an in-flight grammar check does not look failed', (
    tester,
  ) async {
    await pump(
      tester,
      const CallTurn(
        id: 'pending',
        role: Role.user,
        text: 'Hello',
        grammarFailed: true,
        grammarPending: true,
      ),
      locale: 'zh',
    );
    expect(find.text('语法检查失败'), findsNothing);
  });

  testWidgets('a turn that scored 100 still opens, and teaches something', (
    tester,
  ) async {
    // The case the old UI dead-ended on: nothing to correct, so the chip was
    // untappable and the learner got "100" and no way forward.
    await pump(
      tester,
      const CallTurn(
        id: 'u1',
        role: Role.user,
        text: 'I want a coffee',
        reviewed: true,
        grammarScore: 100,
        grammarAlternatives: [
          GrammarAlternative(
            text: "I'd love a coffee.",
            note: 'Warmer, among friends.',
          ),
          GrammarAlternative(
            text: 'Could I get a coffee?',
            note: 'Usual when ordering.',
          ),
        ],
      ),
    );

    await tester.tap(find.text('Grammar'));
    await tester.pump();

    expect(find.text('Other ways to say it'), findsOneWidget);
    expect(find.text("I'd love a coffee."), findsOneWidget);
    expect(find.text('Usual when ordering.'), findsOneWidget);
    // Each alternative is speakable — this is a speaking exercise, and the
    // learner is about to try saying it.
    expect(find.text('Read'), findsNWidgets(3)); // 2 alternatives + the turn
  });

  testWidgets('a scoreless cloud critique can be opened', (tester) async {
    await pump(
      tester,
      const CallTurn(
        id: 'cloud',
        role: Role.user,
        text: 'Hello',
        pronCritique: PronCritique(words: [], overall: 'Clear overall.'),
      ),
    );

    await tester.tap(find.text('Pronunciation'));
    await tester.pump();

    expect(find.text('Clear overall.'), findsOneWidget);
    expect(find.text('null'), findsNothing);
  });

  testWidgets('a flagged word offers both accents, and not the old Yours', (
    tester,
  ) async {
    await pump(
      tester,
      const CallTurn(
        id: 'u1',
        role: Role.user,
        text: 'I visit the museum',
        pronCritique: PronCritique(
          words: [
            PronWordNote(
              word: 'visit',
              issue: PronIssue.unclear,
              detail: 'The vowel was swallowed.',
              how: '',
              ipa: '/ˈvɪz.ɪt/',
            ),
          ],
          overall: 'Clear overall.',
        ),
      ),
    );

    await tester.tap(find.text('Pronunciation'));
    await tester.pump();

    expect(find.text('visit'), findsOneWidget);
    expect(find.text('/ˈvɪz.ɪt/'), findsOneWidget);
    // Human recordings in both accents, since "correct" differs between them.
    expect(find.text('US'), findsOneWidget);
    expect(find.text('UK'), findsOneWidget);
    expect(find.text('Yours'), findsNothing);
    expect(find.text('Target'), findsNothing);
  });
  testWidgets('CALL-31: at the largest text the US and UK buttons fit and '
      'still line up down the panel, in Chinese', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pump(
      tester,
      const CallTurn(
        id: 'u1',
        role: Role.user,
        text: 'I visit the museum',
        pronCritique: PronCritique(
          words: [
            PronWordNote(
              word: 'visit',
              issue: PronIssue.unclear,
              detail: 'The vowel was swallowed.',
              how: '',
            ),
            PronWordNote(
              word: 'museum',
              issue: PronIssue.stress,
              detail: 'Stress the second syllable.',
              how: '',
            ),
          ],
          overall: 'Clear overall.',
        ),
      ),
      locale: 'zh',
      size: const Size(360, 2400),
    );
    final zh = await AppLocalizations.delegate.load(const Locale('zh'));

    await tester.tap(find.text(zh.callPronunciation));
    await tester.pump();

    expect(tester.takeException(), isNull);
    for (final accent in [zh.callPronHearUs, zh.callPronHearUk]) {
      final chips = find.text(accent);
      expect(chips, findsNWidgets(2));
      expect(
        tester.getTopLeft(chips.first).dx,
        tester.getTopLeft(chips.last).dx,
        reason: '$accent lines up in both rows',
      );
    }
  });
  for (final (text, word, accents) in [
    ('I visited the museum with my sister yesterday afternoon', 'museum', 1),
    ('Ayer visité el museo con mi hermana y comimos juntos allí', 'museo', 0),
  ]) {
    testWidgets('an Auto-detect call offers the accents for "$word" '
        'only in an English turn', (tester) async {
      await pump(
        tester,
        CallTurn(
          id: 'auto',
          role: Role.user,
          text: text,
          pronCritique: PronCritique(
            words: [
              PronWordNote(
                word: word,
                issue: PronIssue.unclear,
                detail: 'The vowel was swallowed.',
                how: '',
              ),
            ],
            overall: 'Clear overall.',
          ),
        ),
        language: kCallLanguageAuto,
      );

      await tester.tap(find.text('Pronunciation'));
      await tester.pump();

      expect(find.text(word), findsOneWidget);
      expect(find.text('US'), findsNWidgets(accents));
      expect(find.text('UK'), findsNWidgets(accents));
    });
  }
  // Under 30 Latin letters the detector can't tell the language, so a short
  // turn offers the recordings only for an English word; otherwise the
  // practice phrase keeps its Read (beside the turn's own Read). English words
  // common in other languages but not in those Call offers count (REG-237.2);
  // Italian "come" doesn't, nor do German "Delegation" and Italian "summit",
  // which count for neither side (REG-253 line 1).
  for (final (id, text, word, repeat, accents) in [
    ('REG-234.3', 'Sí, me gusta mucho.', 'gusta', 'me gusta', false),
    (
      'REG-234.3',
      'Je voudrais un café, merci.',
      'voudrais',
      'je voudrais',
      false,
    ),
    ('REG-234.3', 'Museum.', 'museum', 'museum', true),
    ('REG-234.3', 'Yes, the museum.', 'museum', 'the museum', true),
    ('REG-237.2', "That's right.", 'right', 'right', true),
    ('REG-237.2', 'I like water.', 'water', 'water', true),
    ('REG-237.2', 'Listen to me.', 'listen', 'listen', true),
    ('REG-237.2', 'One more word.', 'word', 'word', true),
    ('REG-237.2', 'See you on Wednesday.', 'Wednesday', 'on Wednesday', true),
    ('REG-237.2', 'Come stai?', 'come', 'come stai', false),
    ('REG-253.1', 'Die Delegation.', 'Delegation', 'die Delegation', false),
    ('REG-253.1', 'Il summit di Roma.', 'summit', 'il summit', false),
  ]) {
    testWidgets('$id: a short turn in an Auto-detect call offers the '
        'accents for "$word" only as an English word ("$text")', (
      tester,
    ) async {
      await pump(
        tester,
        CallTurn(
          id: 'short',
          role: Role.user,
          text: text,
          pronCritique: PronCritique(
            words: [
              PronWordNote(
                word: word,
                issue: PronIssue.unclear,
                detail: 'The vowel was swallowed.',
                how: '',
                repeat: repeat,
              ),
            ],
            overall: 'Clear overall.',
          ),
        ),
        language: kCallLanguageAuto,
      );

      await tester.tap(find.text('Pronunciation'));
      await tester.pump();

      expect(find.text('Try saying: $repeat'), findsOneWidget);
      expect(find.text('US'), findsNWidgets(accents ? 1 : 0));
      expect(find.text('UK'), findsNWidgets(accents ? 1 : 0));
      expect(find.text('Read'), findsNWidgets(accents ? 1 : 2));
    });
  }
  testWidgets(
    'sound labels offer repeat reading instead of dead dictionary audio',
    (tester) async {
      await pump(
        tester,
        const CallTurn(
          id: 'sound',
          role: Role.user,
          text: 'think',
          pronCritique: PronCritique(
            overall: 'Practice the sound.',
            words: [
              PronWordNote(
                word: 'th sound',
                issue: PronIssue.unclear,
                detail: 'Unclear',
                how: '',
                repeat: 'think three thoughts',
              ),
            ],
          ),
        ),
      );
      await tester.tap(find.text('Pronunciation'));
      await tester.pump();
      expect(find.text('US'), findsNothing);
      expect(find.text('UK'), findsNothing);
      expect(find.text('Read'), findsNWidgets(2));
    },
  );
}
