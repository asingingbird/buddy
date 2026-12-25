import 'dart:ui' as ui;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_correction_service.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart' show CallLevel;
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, StandardMethodCodec;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// A call whose state the test sets; it starts, resumes and mutes nothing.
class _Call extends CallController {
  _Call(this.initial);
  final CallState initial;
  @override
  CallState build() => initial;
  @override
  Future<void> start({String language = 'en'}) async {}
  @override
  bool get canRedoLastTurn => true;
  @override
  void resume() {}
  @override
  void pause({bool hidden = false}) {}
  @override
  void mute() {}
  @override
  void unmute() {}
  @override
  void requestHints() {}
}

/// A paused call with every kind of turn: a hidden tutor line (Show), a tutor
/// line (Hear again, Report), a reviewed turn (Pronunciation and Grammar with
/// their panels, Replay, Read) and a failed check (the retry chip), the topic
/// pills still up.
CallState _state({bool muted = false, int extraLines = 0}) => CallState(
  phase: CallPhase.paused,
  muted: muted,
  topics: const [CallTopic(label: 'Weekend cooking', opener: 'So, cooking?')],
  turns: [
    const CallTurn(
      id: 'a0',
      role: Role.assistant,
      text: 'A line the learner hid.',
      modelRef: 'p/m',
      hidden: true,
    ),
    for (var i = 0; i < extraLines; i++)
      CallTurn(
        id: 'x$i',
        role: Role.assistant,
        text: 'An earlier line of the call, number $i, long enough to wrap.',
      ),
    const CallTurn(
      id: 'a1',
      role: Role.assistant,
      text: 'Hello there, how was your weekend?',
      modelRef: 'p/m',
    ),
    const CallTurn(
      id: 'u1',
      role: Role.user,
      text: 'I visited the museum and followed the guide.',
      audioPath: '/nonexistent/u1.wav',
      reviewed: true,
      correction: 'I visited the museum and followed the guide around.',
      explanation: 'Around says where you went.',
      grammarScore: 80,
      grammarModelRef: 'p/g',
      grammarAlternatives: [
        GrammarAlternative(text: 'I toured the museum.', note: 'Shorter.'),
      ],
      pronCritique: PronCritique(
        score: 78,
        level: CallLevel.intermediate,
        overall: 'Clear and easy to follow.',
        modelRef: 'p/p',
        words: [
          PronWordNote(
            word: 'visited',
            issue: PronIssue.stress,
            detail: 'Stress the first syllable.',
            how: 'Say VI a little louder.',
          ),
        ],
      ),
    ),
    const CallTurn(
      id: 'u2',
      role: Role.user,
      text: 'And then lunch.',
      grammarFailed: true,
      grammarAttempts: 1,
      grammarError: 'call.grammar:interrupted',
    ),
  ],
);

/// One control: [shape] is its painted shape (its Material or InkWell), [at]
/// where the pointer goes (its centre by default), [focus] an element inside
/// its ink, for the focus check. Every control here is rounded, so the corner
/// of its box stays unlit. A button inside a row that lights too (History's)
/// is compared with the pointer already on the row, [over].
class _Probe {
  _Probe(this.name, this.shape, {this.at, this.focus, this.over});
  final String name;
  final Finder shape;
  final Finder? at;
  final Finder? focus;
  final Finder? over;
}

/// The outermost repaint boundary of the route [element] sits in: the page
/// with its drawer, or a sheet, without the tooltips' overlay entries.
RenderRepaintBoundary _routeBoundary(Element element) {
  RenderObject? node = element.renderObject;
  RenderRepaintBoundary? found;
  while (node != null) {
    if (node is RenderRepaintBoundary) found = node;
    final parent = node.parent;
    if (parent == null || '${parent.runtimeType}'.contains('Theater')) break;
    node = parent;
  }
  return found!;
}

class _Shot {
  _Shot(this.pixels, this.width, this.origin);
  final List<int> pixels;
  final int width;
  final Offset origin;

  /// The largest channel difference from [other] at global [x], [y]; none
  /// off the image.
  int delta(_Shot other, int x, int y) {
    final px = x - origin.dx.round();
    final py = y - origin.dy.round();
    if (px < 0 ||
        py < 0 ||
        px >= width ||
        (py + 1) * width * 4 > pixels.length) {
      return 0;
    }
    final o = (py * width + px) * 4;
    var d = 0;
    for (var c = 0; c < 3; c++) {
      final v = (pixels[o + c] - other.pixels[o + c]).abs();
      if (v > d) d = v;
    }
    return d;
  }
}

Future<_Shot> _shoot(WidgetTester tester, RenderRepaintBoundary b) async {
  final pixels = await tester.runAsync(() async {
    final image = await b.toImage(pixelRatio: 1);
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final width = image.width;
    image.dispose();
    return (data!.buffer.asUint8List(), width);
  });
  return _Shot(pixels!.$1, pixels.$2, b.localToGlobal(Offset.zero));
}

/// Lets a change land and its fade finish, including one a gesture's timer
/// starts (a press in a sheet waits for its drag to give way).
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

/// What is wrong with [probe] lit by [act], if anything: it must light in its
/// own shape, at least half of its inside changed by [minDelta] or more,
/// nothing in a 3 px ring outside it (its invisible target stays dark) and
/// nothing at the corner of its box (it is rounded).
Future<List<String>> _lit(
  WidgetTester tester,
  _Probe probe,
  String what,
  int minDelta,
  Future<void> Function() act,
  Future<void> Function() undo,
) async {
  final rect = tester.getRect(probe.shape);
  final boundary = _routeBoundary(tester.element(probe.shape));
  final before = await _shoot(tester, boundary);
  await act();
  final after = await _shoot(tester, boundary);
  await undo();
  final inner = rect.deflate(2);
  var lit = 0;
  var count = 0;
  for (var y = inner.top.ceil(); y < inner.bottom.floor(); y++) {
    for (var x = inner.left.ceil(); x < inner.right.floor(); x++) {
      count++;
      if (after.delta(before, x, y) >= minDelta) lit++;
    }
  }
  final outer = rect.inflate(3);
  final edge = rect.inflate(1);
  var spilled = 0;
  for (var y = outer.top.floor(); y < outer.bottom.ceil(); y++) {
    for (var x = outer.left.floor(); x < outer.right.ceil(); x++) {
      if (edge.contains(Offset(x + 0.5, y + 0.5))) continue;
      if (after.delta(before, x, y) > 1) spilled++;
    }
  }
  final corner = after.delta(before, rect.left.ceil() + 1, rect.top.ceil() + 1);
  final share = (lit / count * 100).round();
  return [
    if (share < 50) '${probe.name}: $what lights $share% of it',
    if (spilled > 0) '${probe.name}: $what spills $spilled px out of its shape',
    if (corner > 1) '${probe.name}: $what fills its square corner',
  ];
}

/// Hover, and on Call's canvas ([pressAndFocus]) focus and press too, of
/// every probe, each in its own shape; every problem is listed at once.
Future<void> _check(
  WidgetTester tester,
  List<_Probe> probes, {
  required int minDelta,
  required bool pressAndFocus,
  Offset park = const Offset(1, 1),
}) async {
  final problems = <String>[];
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: park);
  try {
    for (final probe in probes) {
      try {
        expect(probe.shape, findsOneWidget, reason: probe.name);
      } on StateError {
        fail('${probe.name}: not found');
      }
      if (probe.at != null) {
        expect(probe.at, findsOneWidget, reason: '${probe.name} pointer');
      }
      final at = tester.getCenter(probe.at ?? probe.shape);
      final from = probe.over == null ? park : tester.getCenter(probe.over!);
      await mouse.moveTo(from);
      await _settle(tester);
      problems.addAll(
        await _lit(
          tester,
          probe,
          'hover',
          minDelta,
          () async {
            await mouse.moveTo(at);
            await _settle(tester);
          },
          () async {
            await mouse.moveTo(park);
            await _settle(tester);
          },
        ),
      );
      if (!pressAndFocus) continue;
      problems.addAll(
        await _lit(
          tester,
          probe,
          'focus',
          minDelta,
          () async {
            await tester.sendKeyEvent(LogicalKeyboardKey.shift);
            Focus.of(tester.element(probe.focus ?? probe.at!)).requestFocus();
            await _settle(tester);
          },
          () async {
            FocusManager.instance.primaryFocus?.unfocus();
            await _settle(tester);
          },
        ),
      );
      problems.addAll(await _press(tester, probe, minDelta, at));
    }
  } finally {
    await mouse.removePointer();
  }
  expect(problems, isEmpty, reason: problems.join('\n'));
}

/// [_lit] for a touch held on [probe] at [at], short of a long press, which a
/// tooltip's tile takes for itself.
Future<List<String>> _press(
  WidgetTester tester,
  _Probe probe,
  int minDelta,
  Offset at,
) async {
  TestGesture? touch;
  return _lit(
    tester,
    probe,
    'press',
    minDelta,
    () async {
      touch = await tester.startGesture(at);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 250));
    },
    () async {
      await touch!.cancel();
      await _settle(tester);
      await tester.pump(const Duration(seconds: 1));
    },
  );
}

Finder _material(Finder of) =>
    find.ancestor(of: of, matching: find.byType(Material)).first;
Finder _inkWell(Finder of) =>
    find.ancestor(of: of, matching: find.byType(InkWell)).first;

/// The painted Material of the button with [tooltip]: an icon button's
/// tooltip sits inside it, a message action's around it.
Finder _button(Finder tooltip) {
  final inside = find.descendant(of: tooltip, matching: find.byType(Material));
  return inside.evaluate().isNotEmpty ? inside.first : _material(tooltip);
}

Finder _icon(Finder of) =>
    find.descendant(of: of, matching: find.byType(Icon)).first;

/// The square of the control tile captioned [caption].
Finder _tile(String caption) => find
    .descendant(
      of: find
          .ancestor(of: find.text(caption), matching: find.byType(Column))
          .first,
      matching: find.byType(Material),
    )
    .first;

void main() {
  late AppDatabase db;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    // Replay builds an AudioPlayer, whose plugin (each player on channels of
    // its own) isn't in the test engine: answer them all with nothing.
    TestDefaultBinaryMessengerBinding
        .instance
        .defaultBinaryMessenger
        .allMessagesHandler = (channel, handler, message) {
      if (channel.startsWith('xyz.luan/audioplayers')) {
        return Future.value(
          const StandardMethodCodec().encodeSuccessEnvelope(null),
        );
      }
      return handler?.call(message);
    };
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding
            .instance
            .defaultBinaryMessenger
            .allMessagesHandler =
        null;
    await db.close();
  });

  Future<AppLocalizations> pumpCall(
    WidgetTester tester, {
    required bool dark,
    bool muted = false,
    Size size = const Size(1280, 1800),
    int extraLines = 0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(IdleCallSpeech()),
        callProvider.overrideWith(
          () => _Call(_state(muted: muted, extraLines: extraLines)),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const CallScreen(),
        theme: dark ? AppTheme.dark() : AppTheme.light(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.pump();
    return AppLocalizations.of(tester.element(find.byType(CallScreen)));
  }

  for (final dark in [false, true]) {
    final appearance = dark ? 'dark' : 'light';
    testWidgets('every control on Call\'s canvas lights on hover, focus and '
        'press in its own shape ($appearance app)', (tester) async {
      final l10n = await pumpCall(tester, dark: dark, muted: dark);
      await tester.tap(find.text(l10n.callPronunciation));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text(l10n.callGrammar));
      await tester.pump(const Duration(milliseconds: 500));

      Finder tip(String m) => findTooltip(m);
      final hints = tip(l10n.callHintsHide).evaluate().isEmpty
          ? tip(l10n.callHintsShow)
          : tip(l10n.callHintsHide);
      final mute = dark ? l10n.callUnmute : l10n.callMute;
      final report = tip(l10n.actionReport);
      final read = find.text(l10n.callHearCorrect);
      final probes = [
        for (final (name, finder) in [
          ('History', tip(l10n.chatHistory)),
          ('New call', tip(l10n.callNewSession)),
          ('Tips', hints),
          ('Search', tip(l10n.commonSearch)),
          ('Outline', tip(l10n.chatOutline)),
        ])
          _Probe(name, _button(finder), focus: _icon(finder)),
        _Probe(
          'Topic pill',
          _material(find.text('Weekend cooking')),
          focus: find.text('Weekend cooking'),
        ),
        _Probe(
          'Circle (Tap to resume)',
          _inkWell(tip(l10n.callTapToResume)),
          focus: tip(l10n.callTapToResume),
        ),
        for (final caption in [
          l10n.callEnd,
          mute,
          l10n.actionRedo,
          l10n.chatOptions,
        ]) ...[
          _Probe(caption, _tile(caption), focus: _icon(_tile(caption))),
          // The caption is the tile's too: a pointer on it lights the square.
          _Probe(
            '$caption (caption)',
            _tile(caption),
            at: find.text(caption),
            focus: _icon(_tile(caption)),
          ),
        ],
        _Probe(
          'Hear again',
          _material(find.text(l10n.callHearAgain)),
          focus: _icon(_material(find.text(l10n.callHearAgain))),
        ),
        for (final (i, name) in [
          'Report (tutor line)',
          'Report (pronunciation)',
          'Report (grammar)',
        ].indexed)
          _Probe(name, _button(report.at(i)), focus: _icon(report.at(i))),
        _Probe(
          'Pronunciation chip',
          _material(find.text(l10n.callPronunciation)),
          focus: find.text(l10n.callPronunciation),
        ),
        _Probe(
          'Grammar chip',
          _material(find.text(l10n.callGrammar)),
          focus: find.text(l10n.callGrammar),
        ),
        _Probe(
          'Grammar retry chip',
          _material(find.text(l10n.callGrammarCheckFailed)),
          focus: find.text(l10n.callGrammarCheckFailed),
        ),
        _Probe(
          'US',
          _inkWell(find.text(l10n.callPronHearUs)),
          focus: find.text(l10n.callPronHearUs),
        ),
        _Probe(
          'UK',
          _inkWell(find.text(l10n.callPronHearUk)),
          focus: find.text(l10n.callPronHearUk),
        ),
        _Probe(
          'Read (other way to say it)',
          _material(read.first),
          focus: _icon(_material(read.first)),
        ),
        _Probe(
          'Replay',
          _material(find.text(l10n.actionReplay)),
          focus: _icon(_material(find.text(l10n.actionReplay))),
        ),
        _Probe(
          'Read',
          _material(read.last),
          focus: _icon(_material(read.last)),
        ),
        _Probe(
          'Show (hidden line)',
          _button(find.widgetWithText(TextButton, l10n.actionShow)),
          focus: find.text(l10n.actionShow),
        ),
      ];
      await _check(tester, probes, minDelta: 12, pressAndFocus: true);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the search bar\'s steps and Scroll to latest message light on '
      'hover', (tester) async {
    final l10n = await pumpCall(
      tester,
      dark: false,
      size: const Size(390, 844),
      extraLines: 30,
    );
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 600));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final latest = findTooltip(l10n.conversationScrollToBottom);
    await _check(
      tester,
      [_Probe('Scroll to latest message', _button(latest))],
      minDelta: 6,
      pressAndFocus: false,
    );
    await tester.tap(findTooltip(l10n.commonSearch));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(find.byType(TextField), 'museum');
    await tester.pump(const Duration(milliseconds: 500));
    await _check(
      tester,
      [
        for (final name in [l10n.searchPreviousMatch, l10n.searchNextMatch])
          _Probe(name, _button(findTooltip(name))),
      ],
      minDelta: 6,
      pressAndFocus: false,
      park: const Offset(195, 700),
    );
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    final appearance = dark ? 'dark' : 'light';
    testWidgets('History\'s rows and buttons light on hover ($appearance '
        'app)', (tester) async {
      await CallRepo(db).saveSession(
        sessionId: 's1',
        language: 'en',
        turns: const [CallTurn(id: 'u', role: Role.user, text: 'Old words')],
      );
      final l10n = await pumpCall(tester, dark: dark);
      await tester.tap(findTooltip(l10n.chatHistory));
      await tester.runAsync(() => pumpEventQueue(times: 30));
      await tester.pumpAndSettle();
      final drawer = find.byType(Drawer);
      Finder inDrawer(Finder f) => find.descendant(of: drawer, matching: f);
      final title = inDrawer(find.text(l10n.commonUntitled));
      await _check(
        tester,
        [
          _Probe('History row', _inkWell(title)),
          for (final name in [
            l10n.historyOpenNamed(l10n.commonUntitled),
            l10n.historyRenameNamed(l10n.commonUntitled),
            l10n.historyDeleteNamed(l10n.commonUntitled),
          ])
            _Probe(name, _button(inDrawer(findTooltip(name))), over: title),
          _Probe(
            l10n.callNewSession,
            _button(inDrawer(findTooltip(l10n.callNewSession))),
          ),
        ],
        minDelta: 6,
        pressAndFocus: false,
        park: tester.getBottomLeft(drawer) + const Offset(8, -8),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Call options light on hover ($appearance app)', (
      tester,
    ) async {
      final l10n = await pumpCall(tester, dark: dark);
      await tester.tap(find.text(l10n.chatOptions));
      await tester.runAsync(() => pumpEventQueue(times: 30));
      await tester.pumpAndSettle();
      final tabs = [
        l10n.callModels,
        l10n.callLanguage,
        l10n.callVoice,
        l10n.callSpeed,
        l10n.callLevel,
      ];
      // The strip's tabs light on hover and press alike.
      final probes = [
        for (final tab in tabs) _Probe('$tab tab', _inkWell(find.text(tab))),
        _Probe('Reply model row', _inkWell(find.text(l10n.callReplyModel))),
      ];
      await _check(tester, probes, minDelta: 6, pressAndFocus: false);
      expect(
        await _press(
          tester,
          probes[3],
          6,
          tester.getCenter(find.text(l10n.callSpeed)),
        ),
        isEmpty,
      );
      for (final (tab, row) in [
        (l10n.callLanguage, l10n.callLanguageEnglish),
        (l10n.callLevel, l10n.callLevelBeginner),
      ]) {
        await tester.tap(find.text(tab));
        await tester.pumpAndSettle();
        await _check(
          tester,
          [_Probe('$tab row', _inkWell(find.text(row).last))],
          minDelta: 6,
          pressAndFocus: false,
        );
      }
      expect(tester.takeException(), isNull);
    });
  }
}
