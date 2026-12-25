import 'dart:async' show unawaited;
import 'dart:math' as math;
import 'dart:ui' show BoxHeightStyle, Tristate;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/call_voices.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/top_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show TestSpeech;
import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// A call whose state the test sets; it starts nothing.
class _Call extends CallController {
  _Call(this.initial);
  final CallState initial;
  @override
  CallState build() => initial;

  @override
  Future<void> start({String language = 'en'}) async {}
}

const _controlIcons = [
  Icons.call_end,
  Icons.mic_none,
  Icons.replay,
  Icons.tune,
];

/// The greeting plays and the tutor offers [topics] (CALL-31's fixture).
CallState _greeting(List<String> topics) => CallState(
  phase: CallPhase.speaking,
  turns: const [
    CallTurn(
      id: 'greeting',
      role: Role.assistant,
      text: 'Hi! What would you like to talk about today?',
      streaming: true,
    ),
  ],
  topics: [
    for (final t in topics) CallTopic(label: t, opener: 'Tell me about $t.'),
  ],
);

Finder get _circle => find.byWidgetPredicate(
  (widget) => widget.runtimeType.toString() == '_PhaseIndicator',
);

Finder _square(IconData icon) =>
    find.ancestor(of: find.byIcon(icon), matching: find.byType(InkWell)).first;

Finder _inList(String text) => find.descendant(
  of: find.byType(FollowingListView<CallTurn>),
  matching: find.text(text),
);

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<AppLocalizations> pumpCall(
    WidgetTester tester,
    CallState state, {
    required Size size,
    double textScale = 1,
    Locale locale = const Locale('en'),
    bool pushed = false,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callProvider.overrideWith(() => _Call(state)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        pushed ? const SizedBox() : const CallScreen(),
        locale: locale,
        theme: AppTheme.light(),
      ),
    );
    if (pushed) {
      // The page Tools opens when Call is off the bar: it has Back.
      unawaited(
        tester
            .state<NavigatorState>(find.byType(Navigator))
            .push(MaterialPageRoute<void>(builder: (_) => const CallScreen())),
      );
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 500));
    return AppLocalizations.of(tester.element(find.byType(CallScreen)));
  }

  group('CALL-31: the circle and the controls always fit', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('at the largest text on a short phone the controls drop '
          'their captions, in one row, and the topic scrolls with the '
          'transcript (${locale.languageCode})', (tester) async {
        final semantics = tester.ensureSemantics();
        // The 320×568 phone's body under the bar at OS text 2.0 (359 px).
        const size = Size(320, 415);
        final l10n = await pumpCall(
          tester,
          _greeting(['Weekend plans']),
          size: size,
          textScale: 2,
          locale: locale,
        );

        expect(tester.takeException(), isNull);
        expect(tester.getSize(_circle), const Size.square(72));
        final tops = <double>{};
        for (final icon in _controlIcons) {
          final square = tester.getRect(_square(icon));
          expect(
            square.bottom,
            lessThanOrEqualTo(size.height),
            reason: '$icon',
          );
          tops.add(square.top);
        }
        expect(tops, hasLength(1), reason: 'one row');
        for (final name in [
          l10n.callEnd,
          l10n.callMute,
          l10n.actionRedo,
          l10n.chatOptions,
        ]) {
          expect(find.text(name), findsNothing, reason: 'no caption: $name');
          expect(
            tester.getSemantics(find.bySemanticsLabel(name)),
            matchesSemantics(
              label: name,
              hint: name == l10n.callMute ? l10n.callMuteHint : null,
              isButton: true,
              hasEnabledState: true,
              isEnabled: name != l10n.actionRedo,
              hasTapAction: name != l10n.actionRedo,
              // Keyboard focus lands on the control's own node (CALL-39.9).
              isFocusable: name != l10n.actionRedo,
              hasFocusAction: name != l10n.actionRedo,
            ),
            reason: name,
          );
        }
        // The topic is a row of the transcript's list: a scroll reaches it.
        await tester.scrollUntilVisible(
          _inList('Weekend plans'),
          40,
          scrollable: find
              .descendant(
                of: find.byType(FollowingListView<CallTurn>),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        expect(_inList('Weekend plans'), findsOneWidget);
        expect(tester.takeException(), isNull);
        semantics.dispose();
      });
    }

    testWidgets('with room, the 72 px circle sits under the topics and the '
        'controls keep their captions', (tester) async {
      final l10n = await pumpCall(
        tester,
        _greeting(['Weekend plans']),
        size: const Size(390, 788),
      );

      expect(tester.takeException(), isNull);
      expect(tester.getSize(_circle), const Size.square(72));
      expect(find.text(l10n.chatOptions), findsOneWidget);
      expect(find.text('Weekend plans'), findsOneWidget);
      expect(_inList('Weekend plans'), findsNothing);
      expect(
        tester.getRect(find.text('Weekend plans')).bottom,
        lessThan(tester.getTopLeft(_circle).dy),
      );
    });

    testWidgets('topics that leave the transcript too little room join its '
        'list, and the controls keep their captions', (tester) async {
      const size = Size(320, 470);
      final l10n = await pumpCall(
        tester,
        _greeting(['Weekend plans', 'Cooking dinner', 'A trip you liked']),
        size: size,
      );

      expect(tester.takeException(), isNull);
      expect(find.text(l10n.chatOptions), findsOneWidget);
      expect(_inList('Weekend plans'), findsOneWidget);
      for (final icon in _controlIcons) {
        expect(
          tester.getRect(_square(icon)).bottom,
          lessThanOrEqualTo(size.height),
        );
      }
    });
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('CALL-32.4: a short page built with the greeting and the '
        'topics opens following the end of the transcript, showing the topic '
        '(${locale.languageCode})', (tester) async {
      // The 320×568 phone's body under the bar at OS text 2.0, as in CALL-31.
      await pumpCall(
        tester,
        _greeting(['Weekend plans']),
        size: const Size(320, 415),
        textScale: 2,
        locale: locale,
      );

      final list = find
          .descendant(
            of: find.byType(FollowingListView<CallTurn>),
            matching: find.byType(Scrollable),
          )
          .first;
      final position = tester.state<ScrollableState>(list).position;
      expect(position.maxScrollExtent, greaterThan(0), reason: 'it scrolls');
      expect(position.pixels, position.maxScrollExtent);
      final view = tester.getRect(list);
      final topic = tester.getRect(_inList('Weekend plans'));
      expect(topic.top, greaterThanOrEqualTo(view.top));
      expect(topic.bottom, lessThanOrEqualTo(view.bottom));
    });
  }

  group('Call options mark the choice with the tick alone', () {
    Future<AppLocalizations> pumpOptions(
      WidgetTester tester, {
      required ThemeData theme,
    }) async {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          speechServiceProvider.overrideWithValue(
            IdleCallSpeech()..cloudReadAloud = true,
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.binding.setSurfaceSize(const Size(600, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const CallScreen(),
          scaffold: true,
          theme: theme,
        ),
      );
      await settleIdleCall(tester, container);
      final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
      await tester.tap(find.text(l10n.chatOptions));
      await tester.runAsync(() => pumpEventQueue(times: 30));
      await tester.pumpAndSettle();
      return l10n;
    }

    Future<void> openTab(WidgetTester tester, String label) async {
      await tester.tap(find.text(label));
      await tester.runAsync(() => pumpEventQueue(times: 10));
      await tester.pumpAndSettle();
    }

    Color? tick(WidgetTester tester) => tester
        .widget<Icon>(
          find.descendant(
            of: find.byType(TabBarView),
            matching: find.byIcon(AppIcons.statusCheck),
          ),
        )
        .color;

    Finder row(String title) => find.ancestor(
      of: find.descendant(
        of: find.byType(ListTile),
        matching: find.text(title),
      ),
      matching: find.byType(ListTile),
    );

    Color? ink(WidgetTester tester, String text) => tester
        .renderObject<RenderParagraph>(
          find.descendant(of: find.byType(ListTile), matching: find.text(text)),
        )
        .text
        .style
        ?.color;

    for (final dark in [false, true]) {
      testWidgets('CALL-32.1: Language and Voice ticks use the primary blue '
          '(${dark ? 'dark' : 'light'})', (tester) async {
        final theme = dark ? AppTheme.dark() : AppTheme.light();
        final l10n = await pumpOptions(tester, theme: theme);
        // #0071E3 in a light app; a dark app keeps #0A84FF.
        final primary = dark
            ? AppColors.accent(Brightness.dark)
            : AppColors.seed;
        expect(theme.colorScheme.primary, primary);

        await openTab(tester, l10n.callLanguage);
        expect(tick(tester), primary);
        await openTab(tester, l10n.callVoice);
        expect(tick(tester), primary);
        await openTab(tester, l10n.callLevel);
        expect(tick(tester), primary);
      });
    }

    testWidgets('REG-232: the selected Language and Level rows read like the '
        'others and are still announced as selected', (tester) async {
      final semantics = tester.ensureSemantics();
      final l10n = await pumpOptions(tester, theme: AppTheme.light());

      await openTab(tester, l10n.callLanguage);
      final english = l10n.callLanguageEnglish;
      final spanish = callLanguageLabel(l10n, 'es');
      expect(ink(tester, english), ink(tester, spanish));
      expect(
        tester.getSemantics(row(english)).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(
        tester.getSemantics(row(spanish)).flagsCollection.isSelected,
        Tristate.isFalse,
      );

      await openTab(tester, l10n.callLevel);
      final current = callLevelTitle(l10n, CallLevel.intermediate);
      final other = callLevelTitle(l10n, CallLevel.beginner);
      expect(ink(tester, current), ink(tester, other));
      expect(
        ink(tester, l10n.callLevelIntermediate),
        ink(tester, l10n.callLevelBeginner),
      );
      expect(
        ink(tester, l10n.callLevelIntermediate),
        isNot(ink(tester, current)),
        reason: 'the description stays grey',
      );
      expect(
        tester.getSemantics(row(current)).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      expect(
        tester.getSemantics(row(other)).flagsCollection.isSelected,
        Tristate.isFalse,
      );
      semantics.dispose();
    });
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('REG-233.6: History names an Auto-detect call as its title '
        'bar does; other calls keep their codes (${locale.languageCode})', (
      tester,
    ) async {
      final speech = TestSpeech(db);
      addTearDown(speech.events.close);
      await tester.runAsync(() async {
        for (final (id, language) in [
          ('auto', kCallLanguageAuto),
          ('es', 'es'),
        ]) {
          await CallRepo(db).saveSession(
            sessionId: id,
            language: language,
            turns: [CallTurn(id: '$id-u', role: Role.user, text: 'Hello')],
          );
        }
      });
      await tester.binding.setSurfaceSize(const Size(600, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          callProvider.overrideWith(() => _Call(const CallState())),
          speechServiceProvider.overrideWithValue(speech),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        l10nProviderHost(container, const CallScreen(), locale: locale),
      );
      await tester.pump();
      final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      for (var i = 0; i < 50 && find.byType(ListView).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pump(const Duration(milliseconds: 400));

      // The row's text after its title; a narrow row draws the language and
      // the time as two lines (REG-234.2), the dot after a no-break space
      // (REG-247.34).
      String subtitle(String id) => tester
          .widgetList<Text>(
            find.descendant(
              of: find.byKey(ValueKey('call-history-row:$id')),
              matching: find.byType(Text),
            ),
          )
          .skip(1)
          .map((t) => t.data ?? '')
          .join(' ')
          .replaceAll('\u00A0', ' ');
      expect(subtitle('auto'), startsWith('${l10n.callLanguageAuto} · '));
      expect(subtitle('es'), startsWith('ES · '));
    });
  }

  for (final textScale in const [1.0, 2.0]) {
    testWidgets('REG-234.2: on a phone 320 to 430 px wide a Chinese History '
        'row breaks its subtitle only between the language and the time '
        '(OS text ×$textScale)', (tester) async {
      final speech = TestSpeech(db);
      addTearDown(speech.events.close);
      final now = DateTime.now().millisecondsSinceEpoch;
      await tester.runAsync(() async {
        for (final (id, minutesAgo) in [('now', 0), ('5m', 5)]) {
          await CallRepo(db).saveSession(
            sessionId: id,
            language: kCallLanguageAuto,
            turns: [CallTurn(id: '$id-u', role: Role.user, text: 'Hello')],
          );
          await db.customStatement(
            'UPDATE call_sessions SET updated_at = ? WHERE id = ?',
            [now - minutesAgo * 60 * 1000, id],
          );
        }
      });
      // The view, not only the surface, so the drawer takes a phone's width.
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          callProvider.overrideWith(() => _Call(const CallState())),
          speechServiceProvider.overrideWithValue(speech),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const CallScreen(),
          locale: const Locale('zh'),
          theme: AppTheme.light(),
        ),
      );
      await tester.pump();
      final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      for (var i = 0; i < 50 && find.byType(ListView).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);

      // The paragraph that draws [phrase] in the row, and how many lines
      // [phrase] takes there.
      RenderParagraph paragraphOf(String id, String phrase) => tester
          .renderObjectList<RenderParagraph>(
            find.descendant(
              of: find.byKey(ValueKey('call-history-row:$id')),
              matching: find.byType(RichText),
            ),
          )
          .firstWhere((p) => p.text.toPlainText().contains(phrase));
      int linesOf(String id, String phrase) {
        final paragraph = paragraphOf(id, phrase);
        final start = paragraph.text.toPlainText().indexOf(phrase);
        return paragraph
            .getBoxesForSelection(
              TextSelection(
                baseOffset: start,
                extentOffset: start + phrase.length,
              ),
              boxHeightStyle: BoxHeightStyle.max,
            )
            .map((box) => box.top)
            .toSet()
            .length;
      }

      // Where the row runs out of room depends on the font, so every width.
      // A part that 0.6 of its size doesn't fit on one line is drawn at 0.6
      // and wraps between its characters instead (owner, 2026-11-11,
      // UNC-187), as 自动检测 · does at OS text ×2 in the narrowest rows here.
      for (var width = 320.0; width <= 430; width += 2) {
        tester.view.physicalSize = Size(width, 640);
        await tester.pump();
        expect(tester.takeException(), isNull);
        for (final (id, time) in [
          ('now', l10n.relTimeJustNow),
          ('5m', l10n.relTimeMinutes(5)),
        ]) {
          for (final phrase in [l10n.callLanguageAuto, time]) {
            if (paragraphOf(id, phrase).textScaler == TextScaler.noScaling) {
              continue;
            }
            expect(linesOf(id, phrase), 1, reason: '$phrase at $width px');
          }
        }
      }
    });
  }

  // On a 320 px phone a History title shares the 80 px column of the line
  // under it; a word wider than the column is drawn smaller, not split.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final (width, textScale) in const [(320.0, 2.0), (390.0, 1.0)]) {
      testWidgets('CALL-32.7: on a ${width.toInt()} px phone at OS text '
          '×$textScale a History title breaks only between words, and is '
          'drawn smaller only for a word wider than its column '
          '(${locale.languageCode})', (tester) async {
        final speech = TestSpeech(db);
        addTearDown(speech.events.close);
        const titles = {
          'museum': 'Museum visit',
          'weekend': 'Weekend plans',
          'coffee': 'Ordering coffee',
          'zh': '周末计划和购物',
        };
        await tester.runAsync(() async {
          for (final MapEntry(key: id, value: title) in titles.entries) {
            await CallRepo(db).saveSession(
              sessionId: id,
              language: 'en',
              turns: [CallTurn(id: '$id-u', role: Role.user, text: 'Hello')],
            );
            await CallRepo(db).setTitle(id, title);
          }
        });
        // Tall, so the drawer builds every row at OS text ×2, where a time
        // of two words takes two lines (XC-45.12).
        tester.view.physicalSize = Size(width, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = textScale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            callProvider.overrideWith(() => _Call(const CallState())),
            speechServiceProvider.overrideWithValue(speech),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const CallScreen(),
            locale: locale,
            theme: AppTheme.light(),
          ),
        );
        await tester.pump();
        tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
        for (
          var i = 0;
          i < 50 && find.byType(ListView).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);

        for (final MapEntry(key: id, value: title) in titles.entries) {
          final text = find.descendant(
            of: find.byKey(ValueKey('call-history-row:$id')),
            matching: find.text(title),
          );
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: text, matching: find.byType(RichText)),
          );
          // The lines a word of the title takes.
          int linesOf(String word) {
            final start = title.indexOf(word);
            return paragraph
                .getBoxesForSelection(
                  TextSelection(
                    baseOffset: start,
                    extentOffset: start + word.length,
                  ),
                  boxHeightStyle: BoxHeightStyle.max,
                )
                .map((box) => box.top)
                .toSet()
                .length;
          }

          // Chinese breaks between any two characters, so it has no word to
          // keep whole and is never drawn smaller.
          if (id != 'zh') {
            for (final word in title.split(' ')) {
              expect(linesOf(word), 1, reason: '"$word" of "$title"');
            }
          }
          // Drawn smaller (its width on screen under its laid-out width) only
          // for a word wider than the column.
          final drawn = tester.getRect(text).width / paragraph.size.width;
          if (id == 'zh' || textScale == 1) {
            expect(drawn, closeTo(1, 0.001), reason: title);
          } else {
            expect(drawn, lessThan(1), reason: title);
          }
        }
      });
    }
  }

  // Call's error line wraps under the transcript (REG-234.4's line takes
  // three lines in English at 390 px); its icon stays on the first line.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final (width, textScale) in const [
      (320.0, 1.0),
      (390.0, 1.0),
      (320.0, 2.0),
      (390.0, 2.0),
    ]) {
      testWidgets('CALL-32.8: a wrapped Call error has its icon on its first '
          'line and the text starting beside it (${locale.languageCode}, '
          '${width.toInt()} px, OS text ×$textScale)', (tester) async {
        final error = (await AppLocalizations.delegate.load(
          locale,
        )).voiceAutoDetectUnsupported;
        await pumpCall(
          tester,
          CallState(error: error),
          size: Size(width, 844),
          textScale: textScale,
          locale: locale,
        );
        expect(tester.takeException(), isNull);
        final icon = tester.getRect(find.byIcon(AppIcons.statusError));
        final text = find.text(error);
        final firstLine = tester
            .renderObject<RenderParagraph>(
              find.descendant(of: text, matching: find.byType(RichText)),
            )
            .getBoxesForSelection(
              const TextSelection(baseOffset: 0, extentOffset: 1),
            )
            .single
            .toRect()
            .shift(tester.getTopLeft(text));
        expect(
          tester.getSize(text).height,
          greaterThan(firstLine.height * 1.5),
        );
        expect(icon.center.dy, closeTo(firstLine.center.dy, 0.5));
        expect(firstLine.left, closeTo(icon.right + AppSpacing.sm, 0.5));
      });
    }
  }

  // The title gets about 52 px between History and New and the tips, Search
  // and Outline buttons on a 320 px phone.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final textScale in const [1.0, 2.0]) {
      testWidgets('CALL-36.2: on a 320 px phone the title shows the whole '
          'language name, drawn smaller between the bar\'s buttons '
          '(${locale.languageCode}, OS text ×$textScale)', (tester) async {
        final l10n = await pumpCall(
          tester,
          const CallState(language: 'en'),
          size: const Size(320, 640),
          textScale: textScale,
          locale: locale,
        );
        final title = find.descendant(
          of: find.byType(AppBar),
          matching: find.text(callLanguageLabel(l10n, 'en')),
        );
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: title, matching: find.byType(RichText)),
        );
        expect(paragraph.didExceedMaxLines, isFalse);
        final rect = tester.getRect(title);
        final tips = find.ancestor(
          of: find.byWidgetPredicate(
            (w) =>
                w is Icon &&
                (w.icon == Icons.lightbulb ||
                    w.icon == Icons.lightbulb_outline),
          ),
          matching: find.byType(TopBarIconButton),
        );
        expect(
          rect.left,
          greaterThanOrEqualTo(
            tester.getRect(findTooltip(l10n.callNewSession)).right,
          ),
        );
        expect(rect.right, lessThanOrEqualTo(tester.getRect(tips).left));
      });
    }
  }

  // CALL-36 line 3: on the page from Tools Back, History and New and the
  // tips, Search and Outline buttons fill a 320 px bar, and the title was
  // drawn in no room at all. Where the bar leaves it less than its least room
  // it takes a row of its own (choice of the coordinator); elsewhere it stays
  // between the buttons.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final width in const [320.0, 360.0]) {
      for (final textScale in const [1.0, 2.0]) {
        for (final pushed in const [true, false]) {
          final where = pushed ? 'page' : 'tab';
          testWidgets('AndChk19Call C3: the $where\'s title keeps a room at '
              '${width.toInt()} px (${locale.languageCode}, OS text '
              '×$textScale)', (tester) async {
            final l10n = await pumpCall(
              tester,
              const CallState(language: 'en'),
              size: Size(width, 640),
              textScale: textScale,
              locale: locale,
              pushed: pushed,
            );
            expect(tester.takeException(), isNull);
            final title = find.descendant(
              of: find.byType(AppBar),
              matching: find.text(callLanguageLabel(l10n, 'en')),
            );
            expect(title, findsOneWidget);
            final paragraph = tester.renderObject<RenderParagraph>(
              find.descendant(of: title, matching: find.byType(RichText)),
            );
            expect(paragraph.didExceedMaxLines, isFalse);
            final rect = tester.getRect(title);
            final natural = paragraph.getMaxIntrinsicWidth(double.infinity);
            // The least room: one button's drawn circle.
            final least = math.min(natural, kTopBarButtonSize);
            expect(
              rect.width,
              greaterThanOrEqualTo(least - 0.5),
              reason: 'drawn in a usable room, not in none',
            );
            expect(rect.left, greaterThanOrEqualTo(0));
            expect(rect.right, lessThanOrEqualTo(width));
            for (final button in tester.widgetList<TopBarIconButton>(
              find.byType(TopBarIconButton),
            )) {
              final box = tester.getRect(find.byWidget(button));
              expect(rect.overlaps(box), isFalse);
            }
            final ownRow = pushed && width == 320;
            final toolbar = tester.getRect(find.byType(NavigationToolbar));
            expect(
              rect.top >= toolbar.bottom,
              ownRow,
              reason: ownRow
                  ? 'a row of its own under the buttons'
                  : 'between the buttons',
            );
          });
        }
      }
    }
  }

  // CALL-31 line 2: in Listening the circle was a button with no name, while
  // every other phase names what a tap does.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('AndChk19Call: the listening circle is named as the voice '
        'input (${locale.languageCode})', (tester) async {
      final semantics = tester.ensureSemantics();
      final l10n = await pumpCall(
        tester,
        const CallState(language: 'en', phase: CallPhase.listening),
        size: const Size(400, 800),
        locale: locale,
      );
      final data = tester.getSemantics(_circle).getSemanticsData();
      expect([
        data.label,
        data.tooltip,
      ], contains(l10n.settingsVoiceVoiceInput));
      semantics.dispose();
    });
  }
}
