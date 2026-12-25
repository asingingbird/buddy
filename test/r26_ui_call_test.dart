import 'dart:math' as math;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart' show ProviderKind, Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

/// A call whose state the test sets; it starts nothing.
class _Call extends CallController {
  _Call(this.initial);
  final CallState initial;

  @override
  CallState build() => initial;

  @override
  Future<void> start({String language = 'en'}) async {}

  /// Shows [next], as the controller would.
  void show(CallState next) => state = next;
}

class _TextSize extends UiTextSizeNotifier {
  _TextSize(this.size);
  final double size;

  @override
  double build() => size;
}

/// Speech whose read-aloud is a cloud voice, for the Speed tab's vendors.
class _CloudSpeech extends IdleCallSpeech {
  @override
  Future<bool> callUsesCloudTts() async => true;
}

const _hints = ["I'd probably go with", 'It reminds me of when'];

/// A learner turn that was reviewed: a corrected sentence, and a
/// Pronunciation review flagging two words.
CallTurn _reviewed(String locale) => CallTurn(
  id: 'u1',
  role: Role.user,
  text: 'I visit the museum and followed the guide.',
  reviewed: true,
  grammarScore: 70,
  correction: 'I visited the museum yesterday and followed the guide.',
  explanation: locale == 'zh'
      ? '“yesterday” 说的是过去的事，用过去时。'
      : 'Use the past tense for something that happened yesterday.',
  pronCritique: locale == 'zh'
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
        ),
);

final _circle = find.byWidgetPredicate(
  (widget) => widget.runtimeType.toString() == '_PhaseIndicator',
);

final _controlTiles = find.byWidgetPredicate(
  (widget) => widget.runtimeType.toString() == '_ControlTile',
);

/// The bar's button whose tooltip is [tooltip], as its 48 px target.
Finder _barButton(String tooltip) =>
    find.byWidgetPredicate((w) => w is IconButton && w.tooltip == tooltip);

/// [box]'s rect on screen.
Rect _onScreen(RenderBox box) =>
    MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size);

/// The paragraph or editable drawing exactly [text] (each render object
/// once: the elements above a render object's own report it too).
RenderBox _textBox(WidgetTester tester, String text) =>
    tester.allRenderObjects.whereType<RenderBox>().toSet().singleWhere(
      (r) =>
          (r is RenderParagraph && r.text.toPlainText() == text) ||
          (r is RenderEditable && r.text?.toPlainText() == text),
    );

/// The union of [text]'s glyph boxes on screen, as drawn.
Rect _glyphs(WidgetTester tester, String text) {
  final box = _textBox(tester, text);
  final selection = TextSelection(baseOffset: 0, extentOffset: text.length);
  final boxes = box is RenderParagraph
      ? box.getBoxesForSelection(selection)
      : (box as RenderEditable).getBoxesForSelection(selection);
  final local = boxes
      .map((b) => b.toRect())
      .reduce((a, b) => a.expandToInclude(b));
  return MatrixUtils.transformRect(box.getTransformTo(null), local);
}

/// The window-space alphabetic baseline of [text]'s first line.
double _baseline(WidgetTester tester, String text) {
  final p = _textBox(tester, text) as RenderParagraph;
  final painter = TextPainter(
    text: p.text,
    textDirection: p.textDirection,
    textScaler: p.textScaler,
    textAlign: p.textAlign,
  )..layout(maxWidth: p.size.width);
  final distance = painter.computeDistanceToActualBaseline(
    TextBaseline.alphabetic,
  );
  painter.dispose();
  final scale = _onScreen(p).height / p.size.height;
  return _onScreen(p).top + distance * scale;
}

/// The tenth-review UI cards of Call's slice, each built with its recommended
/// option (owner, 2026-11-11, “the rest just use your recommended options”):
/// REG-247.21, CALL-37, CALL-38, CALL-39.1 to CALL-39.6 and CALL-39.8.
///
/// Its own file: where text and buttons land depends on the font, so this
/// file draws the app's text in the fonts a phone does, Roboto and Noto Sans
/// CJK SC (support/real_fonts.dart), and they stay loaded for every test here.
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  setUpAll(loadRealFonts);

  void useWindow(
    WidgetTester tester, {
    required Size size,
    FakeViewPadding insets = FakeViewPadding.zero,
    double scale = 1,
    Locale locale = const Locale('en'),
  }) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = insets;
    tester.view.viewPadding = insets;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  }

  /// Call through the real router and shell at [route], showing [state].
  Future<AppLocalizations> pumpShell(
    WidgetTester tester, {
    required String route,
    required Size size,
    FakeViewPadding insets = FakeViewPadding.zero,
    double scale = 1,
    Locale locale = const Locale('en'),
    CallState state = const CallState(),
  }) async {
    useWindow(tester, size: size, insets: insets, scale: scale, locale: locale);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callProvider.overrideWith(() => _Call(state)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go(route);
    await tester.pumpAndSettle();
    return AppLocalizations.of(tester.element(find.byType(CallScreen)));
  }

  /// Call's screen alone in a [size] window, showing [state].
  Future<(AppLocalizations, ProviderContainer)> pumpScreen(
    WidgetTester tester, {
    required Size size,
    FakeViewPadding insets = FakeViewPadding.zero,
    double scale = 1,
    Locale locale = const Locale('en'),
    CallState state = const CallState(),
    double? textSize,
    IdleCallSpeech? speech,
    Future<void> Function(ProviderContainer container)? seed,
  }) async {
    useWindow(tester, size: size, insets: insets, scale: scale, locale: locale);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callProvider.overrideWith(() => _Call(state)),
        speechServiceProvider.overrideWithValue(speech ?? IdleCallSpeech()),
        if (textSize != null)
          uiTextSizeProvider.overrideWith(() => _TextSize(textSize)),
      ],
    );
    addTearDown(container.dispose);
    if (seed != null) await tester.runAsync(() => seed(container));
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const CallScreen(),
        locale: locale,
        // Buddy's Text size, as the app's theme takes it.
        theme: AppTheme.light(themeSize: textSize ?? 14),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.pump();
    return (
      AppLocalizations.of(tester.element(find.byType(CallScreen))),
      container,
    );
  }

  // REG-247.21 (A): the shortest windows put the circle to the conversation's
  // right (CALL-36 line 6), so the empty call's hint names no direction.
  for (final (locale, hint) in const [
    (Locale('en'), 'Tap the circle to start the call 👋'),
    (Locale('zh'), '点击圆圈，开始通话 👋'),
  ]) {
    for (final (name, size, insets) in const [
      (
        'a 360×300 split under a 35 px status bar, the circle beside it',
        Size(360, 300),
        FakeViewPadding(top: 35),
      ),
      ('a 390×844 phone, the circle under it', Size(390, 844), null),
    ]) {
      testWidgets('REG-247.21: in $name the empty call says “$hint”', (
        tester,
      ) async {
        await pumpShell(
          tester,
          route: '/call',
          size: size,
          insets: insets ?? FakeViewPadding.zero,
          locale: locale,
        );
        expect(find.text(hint), findsOneWidget);
        final text = _glyphs(tester, hint);
        final circle = tester.getRect(_circle);
        if (size.height < 400) {
          expect(circle.left, greaterThan(text.right), reason: 'beside');
        } else {
          expect(circle.top, greaterThan(text.bottom), reason: 'under');
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  // CALL-37 (A): Call's page from Tools has six 48 px targets. Where the bar
  // (less any cutout) has no room for them 4 px apart, their gaps close to
  // 2 px, and where even that is too wide, New and Tips move to the title
  // row under Back and Outline; no target ever overlaps another. (Call is on
  // the bar, with no page from Tools, where the bar has room for it: the
  // 320 px window at OS text ×2 is a page from Tools.)
  for (final (name, size, insets, scale) in const [
    ('the 295×320 split with a 32 px cutout', Size(295, 320), 32.0, 1.0),
    ('a 300 px window', Size(300, 640), 0.0, 1.0),
    ('a 312 px window', Size(312, 640), 0.0, 1.0),
    ('a 316 px window', Size(316, 640), 0.0, 1.0),
    ('a 320 px window at OS text ×2', Size(320, 640), 0.0, 2.0),
  ]) {
    testWidgets('CALL-37: in $name no two of the Call page\'s six buttons '
        'overlap', (tester) async {
      final l10n = await pumpShell(
        tester,
        route: '/tools/call',
        size: size,
        insets: FakeViewPadding(left: insets, top: 24),
        scale: scale,
      );
      final targets = {
        for (final tip in [
          l10n.toolsBackToHub,
          l10n.chatHistory,
          l10n.callNewSession,
          l10n.callHintsHide,
          l10n.commonSearch,
          l10n.chatOutline,
        ])
          tip: tester.getRect(_barButton(tip)),
      };
      final rects = targets.values.toList();
      for (var i = 0; i < rects.length; i++) {
        expect(rects[i].size, const Size(48, 48));
        expect(rects[i].left, greaterThanOrEqualTo(insets));
        expect(rects[i].right, lessThanOrEqualTo(size.width));
        for (var j = i + 1; j < rects.length; j++) {
          final overlap = rects[i].intersect(rects[j]);
          expect(
            overlap.width > 0.01 && overlap.height > 0.01,
            isFalse,
            reason:
                '${targets.keys.elementAt(i)} ${rects[i]} and '
                '${targets.keys.elementAt(j)} ${rects[j]}',
          );
        }
      }
      final room = size.width - insets;
      final back = targets[l10n.toolsBackToHub]!;
      final history = targets[l10n.chatHistory]!;
      final newChat = targets[l10n.callNewSession]!;
      final tips = targets[l10n.callHintsHide]!;
      final search = targets[l10n.commonSearch]!;
      final outline = targets[l10n.chatOutline]!;
      if (room < 312) {
        // Back, History, Search and Outline in the bar; New under Back and
        // Tips under Outline, the title between them.
        for (final r in [history, search, outline]) {
          expect(r.top, back.top);
        }
        expect(newChat.top, greaterThanOrEqualTo(back.bottom));
        expect(tips.top, newChat.top);
        expect(newChat.left, back.left);
        expect(tips.right, outline.right);
        final title = _glyphs(tester, callLanguageLabel(l10n, 'en'));
        expect(title.left, greaterThanOrEqualTo(newChat.right));
        expect(title.right, lessThanOrEqualTo(tips.left));
      } else {
        final row = [back, history, newChat, tips, search, outline];
        final gap = room < 320 ? 2.0 : 4.0;
        for (final r in row) {
          expect(r.top, back.top);
        }
        for (final (a, b) in [
          (back, history),
          (history, newChat),
          (tips, search),
          (search, outline),
        ]) {
          expect(b.left - a.right, moreOrLessEquals(gap, epsilon: 0.01));
        }
      }
      expect(tester.takeException(), isNull);
    });
  }

  // CALL-39.8 (A): the bar decides where its title goes from its own width,
  // without a cutout or a side navigation bar, so a bar with less than one
  // button's room for the title gives it its own row, at full size.
  for (final (name, insets) in const [
    (
      'a 316×320 window with a 48 px side bar',
      FakeViewPadding(top: 24, right: 48),
    ),
    (
      'a 320×320 window with a 32 px cutout',
      FakeViewPadding(top: 24, left: 32),
    ),
  ]) {
    testWidgets('CALL-39.8: in $name Call\'s title takes its own row under '
        'the buttons, at full size', (tester) async {
      final size = Size(insets.right > 0 ? 316 : 320, 320);
      final l10n = await pumpShell(
        tester,
        route: '/call',
        size: size,
        insets: insets,
      );
      final title = callLanguageLabel(l10n, 'en');
      final p = _textBox(tester, title) as RenderParagraph;
      final drawn = _onScreen(p);
      expect(
        p.size.width,
        moreOrLessEquals(
          p.getMaxIntrinsicWidth(double.infinity),
          epsilon: 0.01,
        ),
        reason: 'laid out on one line',
      );
      expect(drawn.width, moreOrLessEquals(p.size.width, epsilon: 0.01));
      final history = tester.getRect(_barButton(l10n.chatHistory));
      expect(drawn.top, greaterThanOrEqualTo(history.bottom));
      expect(tester.takeException(), isNull);
    });
  }

  /// Opens Call's options on the Speed tab; returns the tab's page.
  Future<Rect> openSpeed(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.tune));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.pumpAndSettle();
    DefaultTabController.of(
      tester.element(find.byType(TabBarView)),
    ).animateTo(3);
    await tester.pumpAndSettle();
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.pumpAndSettle();
    return tester.getRect(find.byType(TabBarView));
  }

  // CALL-38 (A): the Speed tab scrolls, like the sheet's other tabs, where
  // the sheet is too short for it; nothing overflows and the slider and its
  // hint can be scrolled whole into view.
  for (final (name, size, scale, locale) in const [
    ('a 640×360 phone on its side', Size(640, 360), 1.0, Locale('en')),
    ('a 320 px phone at OS text ×2', Size(320, 640), 2.0, Locale('en')),
    ('a 320 px phone at OS text ×2', Size(320, 640), 2.0, Locale('zh')),
  ]) {
    testWidgets('CALL-38: in $name the Speed tab scrolls to its slider and '
        'hint (${locale.languageCode})', (tester) async {
      final (l10n, _) = await pumpScreen(
        tester,
        size: size,
        insets: const FakeViewPadding(top: 24, bottom: 48),
        scale: scale,
        locale: locale,
      );
      final page = await openSpeed(tester);
      expect(tester.takeException(), isNull, reason: 'nothing overflows');
      for (final part in [find.byType(Slider), find.text(l10n.callSpeedHint)]) {
        await tester.ensureVisible(part);
        await tester.pumpAndSettle();
        final rect = tester.getRect(part);
        expect(rect.top, greaterThanOrEqualTo(page.top - 0.01));
        expect(rect.bottom, lessThanOrEqualTo(page.bottom + 0.01));
      }
    });
  }

  // Where the tab fits (a 390 px phone), it stays at the page's top, its
  // first line 16 px under the tabs as every tab's first content (owner,
  // 2026-11-28, CALL-55.4 A), in 24 px sides, nothing to scroll.
  testWidgets('CALL-38: on a 390 px phone the Speed tab stays at the top of '
      'its page', (tester) async {
    final (l10n, _) = await pumpScreen(
      tester,
      size: const Size(390, 844),
      insets: const FakeViewPadding(top: 24, bottom: 48),
    );
    final page = await openSpeed(tester);
    final value = tester.getRect(find.text(l10n.callSpeedDisplay('1.00')));
    expect(value.top, moreOrLessEquals(page.top + 16, epsilon: 0.01));
    expect(
      tester.getRect(find.text(l10n.callSpeedHint)).bottom,
      lessThan(page.bottom),
    );
    expect(tester.takeException(), isNull);
  });

  // CALL-39.1 (A): a voice without speed control says so in the tab's 24 px
  // sides, its lines centred, rather than flush against the sheet's edge.
  // It stays centred in the page; on a page too short to centre it, it
  // starts 16 px under the tabs as every tab's first content (owner,
  // 2026-11-28, CALL-55.4 A).
  for (final (size, scale, locale, short) in const [
    (Size(390, 844), 1.0, Locale('en'), false),
    (Size(320, 640), 2.0, Locale('zh'), false),
    (Size(640, 360), 2.0, Locale('zh'), true),
  ]) {
    testWidgets('CALL-39.1: at ${size.width.toInt()}×${size.height.toInt()} '
        '×$scale the speed-unavailable text is centred in 24 px sides'
        '${short ? ', from 16 px under the tabs' : ' and in the page'} '
        '(${locale.languageCode})', (tester) async {
      final (l10n, _) = await pumpScreen(
        tester,
        size: size,
        insets: const FakeViewPadding(top: 24, bottom: 48),
        scale: scale,
        locale: locale,
        speech: _CloudSpeech(),
        seed: (container) async {
          await container
              .read(providerRepoProvider)
              .upsertProvider(
                const ent.Provider(
                  id: 'voice',
                  name: 'Voice',
                  kind: ProviderKind.openAiCompatible,
                  baseUrl: 'https://voice.example',
                  keyRef: 'voice.key',
                  extraHeaders: {'x-voice-vendor': 'deepgram'},
                ),
              );
          await container
              .read(settingsRepoProvider)
              .setString('voice.tts.readaloud.model', 'voice/model');
        },
      );
      final page = await openSpeed(tester);
      final message = l10n.callSpeedUnavailable;
      expect(find.text(message), findsOneWidget);
      final p = _textBox(tester, message) as RenderParagraph;
      expect(p.textAlign, TextAlign.center);
      final glyphs = _glyphs(tester, message);
      final left = glyphs.left - page.left;
      final right = page.right - glyphs.right;
      expect(left, greaterThanOrEqualTo(24 - 0.01));
      expect(right, greaterThanOrEqualTo(24 - 0.01));
      // Centred: the widest line's gaps differ by at most a trailing space.
      expect((left - right).abs(), lessThan(5));
      final text = tester.getRect(find.text(message));
      if (short) {
        expect(text.height + 32, greaterThan(page.height), reason: 'short');
        expect(text.top, moreOrLessEquals(page.top + 16, epsilon: 0.01));
      } else {
        expect(
          text.top - page.top,
          moreOrLessEquals(page.bottom - text.bottom, epsilon: 0.5),
          reason: 'centred in the page',
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  // CALL-39.2 (A): the four captioned controls, each as wide as its widest
  // caption, evenly spaced with the closest captions 24 px apart, and centred
  // on the circle; where even spacing has no room, still one row centred on
  // the circle, the captions closer.
  List<Rect> tiles(WidgetTester tester) => [
    for (var i = 0; i < 4; i++) tester.getRect(_controlTiles.at(i)),
  ];
  List<double> squares(WidgetTester tester) => [
    for (var i = 0; i < 4; i++)
      tester
          .getRect(
            find
                .descendant(
                  of: _controlTiles.at(i),
                  matching: find.byType(Icon),
                )
                .first,
          )
          .center
          .dx,
  ];
  // Chinese captions are checked in the renders: the test fonts draw no CJK
  // glyphs at their width, so every Chinese caption would fit the square.
  for (final (name, size, scale, locale, textSize, muted, even) in const [
    ('360 px at OS text ×1.3', Size(360, 780), 1.3, 'en', null, false, true),
    (
      '360 px at Text size 20, muted',
      Size(360, 780),
      1.0,
      'en',
      20.0,
      true,
      true,
    ),
    ('412 px at OS text ×2', Size(412, 915), 2.0, 'en', null, false, false),
  ]) {
    testWidgets('CALL-39.2: at $name the captioned controls are '
        '${even ? 'evenly spaced and ' : ''}centred on the circle ($locale)', (
      tester,
    ) async {
      final (l10n, _) = await pumpScreen(
        tester,
        size: size,
        scale: scale,
        locale: Locale(locale),
        textSize: textSize,
        state: CallState(phase: CallPhase.listening, muted: muted),
      );
      expect(find.text(l10n.callEnd), findsOneWidget, reason: 'captioned');
      final row = tiles(tester);
      for (final t in row) {
        expect(t.top, row.first.top, reason: 'one row');
      }
      final centres = squares(tester);
      expect(
        (centres.first + centres.last) / 2,
        moreOrLessEquals(tester.getRect(_circle).center.dx, epsilon: 0.5),
        reason: 'centred on the circle',
      );
      final gaps = [for (var i = 1; i < 4; i++) row[i].left - row[i - 1].right];
      if (even) {
        for (var i = 2; i < 4; i++) {
          expect(
            centres[i] - centres[i - 1],
            moreOrLessEquals(centres[1] - centres[0], epsilon: 0.5),
            reason: 'evenly spaced: $centres',
          );
        }
        expect(gaps.reduce(math.min), moreOrLessEquals(24, epsilon: 0.5));
      } else {
        expect(gaps.reduce(math.min), greaterThanOrEqualTo(8 - 0.01));
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('CALL-39.2: muting moves none of the controls', (tester) async {
    final (_, container) = await pumpScreen(
      tester,
      size: const Size(360, 780),
      scale: 1.3,
      state: const CallState(phase: CallPhase.listening),
    );
    final before = squares(tester);
    (container.read(callProvider.notifier) as _Call).show(
      const CallState(phase: CallPhase.listening, muted: true),
    );
    await tester.pump();
    final after = squares(tester);
    for (var i = 0; i < 4; i++) {
      expect(after[i], moreOrLessEquals(before[i], epsilon: 0.01));
    }
  });

  // CALL-39.3 (A): the Grammar panel's wand is centred on the corrected
  // sentence's first line, and no taller than that line.
  for (final (name, size, scale, textSize) in const [
    ('a 320 px phone at OS text ×2', Size(320, 2000), 2.0, null),
    ('a 390 px phone at Text size 20', Size(390, 2000), 1.0, 20.0),
    ('a 390 px phone at OS text ×1', Size(390, 2000), 1.0, null),
  ]) {
    testWidgets('CALL-39.3: on $name the wand sits on the corrected '
        'sentence\'s first line', (tester) async {
      final turn = _reviewed('en');
      final (l10n, _) = await pumpScreen(
        tester,
        size: size,
        scale: scale,
        textSize: textSize,
        state: CallState(turns: [turn]),
      );
      await tester.tap(find.text(l10n.callGrammar));
      await tester.pump();
      final wand = tester.getRect(find.byIcon(Icons.auto_fix_high));
      final sentence = _textBox(tester, turn.correction!) as RenderEditable;
      final line = sentence.preferredLineHeight;
      final firstLine = _onScreen(sentence).top + line / 2;
      expect(wand.center.dy, moreOrLessEquals(firstLine, epsilon: 0.5));
      expect(wand.height, lessThanOrEqualTo(line + 0.01));
      expect(tester.takeException(), isNull);
    });
  }

  // CALL-39.4 (A): the Pronunciation panel's tags take one column, so every
  // word's advice starts at one place, and each tag sits on its word's
  // baseline.
  for (final locale in const ['en', 'zh']) {
    testWidgets('CALL-39.4: the flagged words start at one place, each tag '
        'on its word\'s baseline ($locale)', (tester) async {
      final (l10n, _) = await pumpScreen(
        tester,
        size: const Size(390, 2000),
        locale: Locale(locale),
        state: CallState(turns: [_reviewed(locale)]),
      );
      await tester.tap(find.text(l10n.callPronunciation));
      await tester.pump();
      expect(
        _glyphs(tester, 'followed').left,
        moreOrLessEquals(_glyphs(tester, 'visited').left, epsilon: 0.01),
      );
      for (final (word, tag) in [
        ('visited', l10n.callPronIssueStress),
        ('followed', l10n.callPronIssueUnclear),
      ]) {
        expect(
          _baseline(tester, tag),
          moreOrLessEquals(_baseline(tester, word), epsilon: 0.5),
          reason: '$tag on $word',
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  // CALL-39.5 (A): a turn's chips keep one width, the widest chip's, when a
  // panel opens between them.
  for (final (locale, open) in const [('en', 'pron'), ('zh', 'grammar')]) {
    testWidgets(
      'CALL-39.5: opening the ${open == 'pron' ? 'Pronunciation' : 'Grammar'} '
      'panel resizes none of the chips ($locale)',
      (tester) async {
        final (l10n, _) = await pumpScreen(
          tester,
          size: const Size(390, 1400),
          locale: Locale(locale),
          state: CallState(turns: [_reviewed(locale)]),
        );
        Rect chip(String label) => tester.getRect(
          find
              .ancestor(of: find.text(label), matching: find.byType(InkWell))
              .first,
        );
        // The turn's Read pill, alone in its row, as wide as the row.
        Rect read() => tester.getRect(
          find
              .byWidgetPredicate(
                (w) => w.runtimeType.toString() == '_SpeakTextButton',
              )
              .first,
        );
        List<Rect> chips() => [
          chip(l10n.callPronunciation),
          chip(l10n.callGrammar),
          read(),
        ];
        final closed = chips();
        for (final c in closed) {
          expect(c.width, moreOrLessEquals(closed[0].width, epsilon: 0.01));
          expect(c.right, moreOrLessEquals(closed[0].right, epsilon: 0.01));
        }
        await tester.tap(
          find.text(open == 'pron' ? l10n.callPronunciation : l10n.callGrammar),
        );
        await tester.pump();
        final opened = chips();
        for (var i = 0; i < closed.length; i++) {
          expect(
            opened[i].left,
            moreOrLessEquals(closed[i].left, epsilon: 0.01),
          );
          expect(
            opened[i].width,
            moreOrLessEquals(closed[i].width, epsilon: 0.01),
          );
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  // CALL-39.6 (A): the tips are plain text under one selection area, so they
  // end where their label ends.
  for (final (size, scale) in const [
    (Size(390, 844), 1.0),
    (Size(412, 915), 2.0),
  ]) {
    testWidgets('CALL-39.6: at ${size.width.toInt()} px ×$scale the tips end '
        'where their label ends', (tester) async {
      final (l10n, _) = await pumpScreen(
        tester,
        size: size,
        scale: scale,
        state: const CallState(
          phase: CallPhase.listening,
          turns: [
            CallTurn(
              id: 'a1',
              role: Role.assistant,
              text: 'What did you see there?',
            ),
          ],
          hints: _hints,
        ),
      );
      final label = _glyphs(tester, l10n.callHintsLabel);
      for (final tip in ["I'd probably go with…", 'It reminds me of when…']) {
        expect(
          _glyphs(tester, tip).right,
          moreOrLessEquals(label.right, epsilon: 0.5),
          reason: tip,
        );
      }
      expect(
        find.ancestor(
          of: find.text("I'd probably go with…"),
          matching: find.byType(SelectionArea),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
