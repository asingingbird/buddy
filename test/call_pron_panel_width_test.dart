import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart'
    show CallLevel, callLevelTitle;
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// A call whose state the test sets; it starts nothing.
class _Call extends CallController {
  _Call(this.initial);
  final CallState initial;
  @override
  CallState build() => initial;

  @override
  Future<void> start({String language = 'en'}) async {}
}

/// The review's two flagged words, with the advice in the app's language.
PronCritique _critique(String locale) => locale == 'zh'
    ? const PronCritique(
        score: 78,
        level: CallLevel.intermediate,
        overall: '清晰易懂，语速平稳。',
        words: [
          PronWordNote(
            word: 'visited',
            issue: PronIssue.stress,
            detail: '重音放在第一个音节。',
            how: '把 VI 读得响一点：VI-si-ted。',
          ),
          PronWordNote(
            word: 'followed',
            issue: PronIssue.unclear,
            detail: '最后一个音被吞掉了。',
            how: '用清楚的 D 音结尾。',
          ),
        ],
      )
    : const PronCritique(
        score: 78,
        level: CallLevel.intermediate,
        overall: 'Clear and easy to follow. Nice, steady pace.',
        words: [
          PronWordNote(
            word: 'visited',
            issue: PronIssue.stress,
            detail: 'Stress the first syllable.',
            how: 'Say VI a little louder: VI-si-ted.',
          ),
          PronWordNote(
            word: 'followed',
            issue: PronIssue.unclear,
            detail: 'The last sound was swallowed.',
            how: 'Finish on a clear D sound.',
          ),
        ],
      );

/// CALL-33 (owner, 2026-11-10): where a flagged word's advice would be
/// narrower than its longest word beside the tag and the US and UK buttons,
/// the buttons go under the advice, side by side at the row's end, and the
/// tag above it if that is not enough; rows with room keep the buttons in a
/// column that lines up down the panel (CALL-31).
///
/// Its own file: the advice's room depends on the font, so this file draws
/// the app's text in the fonts a phone does, Roboto and Noto Sans CJK SC
/// (support/real_fonts.dart), and they stay loaded for every test here.
void main() {
  setUpAll(loadRealFonts);

  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  /// Call in a phone [width] wide (tall, so the whole panel shows) at OS text
  /// [textScale], with a reviewed English turn whose Pronunciation panel is
  /// open; [language] is the call's.
  Future<AppLocalizations> pumpPanel(
    WidgetTester tester, {
    required double width,
    required double textScale,
    required String locale,
    String language = 'en',
    PronCritique? critique,
  }) async {
    tester.view.physicalSize = Size(width, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callProvider.overrideWith(
          () => _Call(
            CallState(
              language: language,
              turns: [
                CallTurn(
                  id: 'u1',
                  role: Role.user,
                  text: 'I visited the museum and followed the guide.',
                  pronCritique: critique ?? _critique(locale),
                ),
              ],
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const CallScreen(),
        locale: Locale(locale),
        theme: AppTheme.light(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
    await tester.tap(find.text(l10n.callPronunciation));
    await tester.pump();
    return l10n;
  }

  /// The paragraph that draws exactly [text].
  RenderParagraph paragraph(WidgetTester tester, String text) => tester
      .renderObjectList<RenderParagraph>(find.byType(RichText))
      .singleWhere((p) => p.text.toPlainText() == text);

  /// The rect [text] is drawn in, on screen.
  Rect drawn(WidgetTester tester, String text) {
    final p = paragraph(tester, text);
    return MatrixUtils.transformRect(
      p.getTransformTo(null),
      Offset.zero & p.size,
    );
  }

  /// The tag of a word with [issue].
  String tagOf(AppLocalizations l10n, PronIssue issue) => switch (issue) {
    PronIssue.stress => l10n.callPronIssueStress,
    PronIssue.unclear => l10n.callPronIssueUnclear,
    PronIssue.mispronounced => l10n.callPronIssueSound,
  };

  /// Every text of the open panel, as the learner reads it.
  List<String> panelTexts(AppLocalizations l10n, PronCritique critique) => [
    l10n.callPronScoreContext(callLevelTitle(l10n, critique.level!)),
    critique.overall,
    for (final w in critique.words) ...[
      tagOf(l10n, w.issue),
      w.word,
      w.detail,
      w.how,
      if (w.repeat != null) l10n.callPronRepeat(w.repeat!),
    ],
  ];

  final cjk = RegExp(r'[\u3000-\u303f\u4e00-\u9fff\uff00-\uffef]');

  /// Fails where [text] breaks inside a word, or is drawn smaller than its
  /// size: each run of it between two spaces, or after a hyphen, sits on one
  /// line, but for Chinese, which may break between any two characters.
  void expectWhole(WidgetTester tester, String text, String where) {
    final p = paragraph(tester, text);
    expect(
      drawn(tester, text).width,
      moreOrLessEquals(p.size.width, epsilon: 0.01),
      reason: '"$text" is drawn at its size ($where)',
    );
    for (final match in RegExp(r'[^\s-]+-?').allMatches(text)) {
      if (cjk.hasMatch(match[0]!)) continue;
      final tops = p
          .getBoxesForSelection(
            TextSelection(baseOffset: match.start, extentOffset: match.end),
          )
          .map((box) => box.top)
          .toSet();
      expect(tops, hasLength(1), reason: '"${match[0]}" of "$text" ($where)');
    }
  }

  for (final locale in const ['en', 'zh']) {
    for (final width in const [320.0, 360.0, 390.0]) {
      for (final textScale in const [1.3, 2.0]) {
        testWidgets('CALL-33: at ${width.toInt()} px and OS text ×$textScale '
            'no word of the Pronunciation panel breaks, and US and UK sit '
            'beside the advice or side by side under it ($locale)', (
          tester,
        ) async {
          final l10n = await pumpPanel(
            tester,
            width: width,
            textScale: textScale,
            locale: locale,
          );
          expect(tester.takeException(), isNull);
          final critique = _critique(locale);
          final where = '${width.toInt()} px ×$textScale';
          for (final text in panelTexts(l10n, critique)) {
            expectWhole(tester, text, where);
          }
          final us = find.text(l10n.callPronHearUs);
          final uk = find.text(l10n.callPronHearUk);
          expect(us, findsNWidgets(critique.words.length));
          for (final (i, w) in critique.words.indexed) {
            final usRect = tester.getRect(us.at(i));
            final ukRect = tester.getRect(uk.at(i));
            final advice = drawn(tester, w.how);
            final beside =
                usRect.left == ukRect.left &&
                ukRect.top >= usRect.bottom &&
                usRect.left >= advice.right;
            final under =
                usRect.top == ukRect.top &&
                usRect.right <= ukRect.left &&
                usRect.top >= advice.bottom;
            expect(beside || under, isTrue, reason: '${w.word} ($where)');
          }
        });
      }
    }
  }

  // Where there is room, nothing moves: the tag, the advice and the US and
  // UK buttons side by side, the buttons one above the other, lined up down
  // the panel.
  for (final locale in const ['en', 'zh']) {
    for (final (width, textScale) in const [
      (320.0, 1.0),
      (360.0, 1.0),
      (390.0, 1.0),
      (430.0, 1.0),
      (430.0, 1.3),
      (430.0, 2.0),
    ]) {
      testWidgets('CALL-33: at ${width.toInt()} px and OS text ×$textScale '
          'the tag, the advice and US and UK stay side by side ($locale)', (
        tester,
      ) async {
        final l10n = await pumpPanel(
          tester,
          width: width,
          textScale: textScale,
          locale: locale,
        );
        expect(tester.takeException(), isNull);
        final critique = _critique(locale);
        final us = find.text(l10n.callPronHearUs);
        final uk = find.text(l10n.callPronHearUk);
        final lefts = <double>{};
        for (final (i, w) in critique.words.indexed) {
          final word = drawn(tester, w.word);
          final tag = drawn(tester, tagOf(l10n, w.issue));
          final usRect = tester.getRect(us.at(i));
          final ukRect = tester.getRect(uk.at(i));
          expect(tag.right, lessThanOrEqualTo(word.left), reason: w.word);
          expect(tag.top, lessThan(word.bottom), reason: w.word);
          for (final text in [w.word, w.detail, w.how]) {
            expect(
              drawn(tester, text).right,
              lessThanOrEqualTo(usRect.left),
              reason: text,
            );
          }
          expect(usRect.top, lessThan(word.bottom), reason: w.word);
          expect(ukRect.left, usRect.left, reason: w.word);
          expect(ukRect.top, greaterThanOrEqualTo(usRect.bottom));
          lefts.add(usRect.left);
        }
        expect(lefts, hasLength(1), reason: 'US lines up down the panel');
      });
    }
  }

  testWidgets('CALL-33: in a Spanish call at 320 px and OS text ×2 a '
      "phrase's Read goes under its advice, which keeps its words whole", (
    tester,
  ) async {
    const critique = PronCritique(
      overall: 'Bien en general.',
      words: [
        PronWordNote(
          word: 'museo',
          issue: PronIssue.mispronounced,
          detail: 'The vowels were swallowed.',
          how: 'Open each vowel fully.',
          repeat: 'el museo',
        ),
      ],
    );
    final l10n = await pumpPanel(
      tester,
      width: 320,
      textScale: 2,
      locale: 'en',
      language: 'es',
      critique: critique,
    );
    expect(tester.takeException(), isNull);
    for (final text in [
      critique.overall,
      l10n.callPronIssueSound,
      'museo',
      'The vowels were swallowed.',
      'Open each vowel fully.',
      l10n.callPronRepeat('el museo'),
    ]) {
      expectWhole(tester, text, '320 px ×2');
    }
    final read = find.text(l10n.callHearCorrect);
    // The phrase's, then the turn's own under the panel.
    expect(read, findsNWidgets(2));
    expect(
      tester.getRect(read.first).top,
      greaterThanOrEqualTo(
        drawn(tester, l10n.callPronRepeat('el museo')).bottom,
      ),
    );
  });
}
