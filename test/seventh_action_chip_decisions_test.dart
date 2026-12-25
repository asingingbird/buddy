import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/features/providers/provider_test_button.dart';
import 'package:buddy/features/voice/read_aloud_button.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Reading without speech: Read starts it, Stop and [finish] end it.
class _Voice extends VoiceStatusController {
  int stops = 0;

  @override
  VoiceStatus build() => const VoiceStatus();

  @override
  Future<void> toggle(String messageId, String text) async => state =
      VoiceStatus(activity: VoiceActivity.reading, playingMessageId: messageId);

  @override
  Future<void> stop() async {
    stops++;
    finish();
  }

  void finish() => state = const VoiceStatus();
}

/// The widget of type [T] around the primary focus, if any.
T? _focusedIn<T extends Widget>() => FocusManager.instance.primaryFocus?.context
    ?.findAncestorWidgetOfExactType<T>();

/// The text inside the button that has the primary focus; null when no
/// button has it (the focus fell back to a scope).
String? _focusedText() {
  final focused = FocusManager.instance.primaryFocus?.context;
  if (focused == null ||
      focused.findAncestorWidgetOfExactType<InkWell>() == null) {
    return null;
  }
  return find
      .descendant(
        of: find.byElementPredicate((e) => e == focused),
        matching: find.byType(Text),
      )
      .evaluate()
      .map((e) => (e.widget as Text).data)
      .join(' ');
}

void main() {
  // XC-31: the action and the Stop that replaces it are different widgets, so
  // the focused one was disposed and Flutter refocused the control focused
  // before it (Retry); a second Enter then regenerated the reply.
  group('XC-31 focus stays with an action and its Stop', () {
    late ProviderContainer scope;
    late _Voice voice;
    late int retries;

    Future<void> pumpReplyRow(WidgetTester tester) async {
      retries = 0;
      scope = ProviderContainer(
        overrides: [voiceStatusProvider.overrideWith(_Voice.new)],
      );
      addTearDown(scope.dispose);
      voice = scope.read(voiceStatusProvider.notifier) as _Voice;
      // A Chat reply's row: Copy, Retry, Read, Share.
      await tester.pumpWidget(
        l10nProviderHost(
          scope,
          Scaffold(
            body: MessageActions(
              edge: MessageActionsEdge.start,
              children: [
                const CopyButton(text: 'Read this'),
                MessageActionButton(
                  icon: AppIcons.retry,
                  label: 'Retry',
                  onPressed: () => retries++,
                ),
                const ReadAloudButton(messageId: 'reply', text: 'Read this'),
                MessageActionButton(
                  icon: AppIcons.share,
                  label: 'Share',
                  onPressed: () {},
                ),
              ],
            ),
          ),
        ),
      );
    }

    Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }

    testWidgets('Enter on Read focuses its Stop; Read gets focus back', (
      tester,
    ) async {
      await pumpReplyRow(tester);
      // Copy, Retry, then Read.
      for (var i = 0; i < 3; i++) {
        await press(tester, LogicalKeyboardKey.tab);
      }
      expect(_focusedIn<ReadAloudButton>(), isNotNull);

      await press(tester, LogicalKeyboardKey.enter);
      expect(find.byType(MessageActionStop), findsOneWidget);
      expect(_focusedIn<MessageActionStop>(), isNotNull);

      // A second Enter stops the reading instead of running Retry.
      await press(tester, LogicalKeyboardKey.enter);
      expect(voice.stops, 1);
      expect(retries, 0);
      expect(find.byType(MessageActionStop), findsNothing);
      expect(_focusedIn<ReadAloudButton>(), isNotNull);

      // Read again; the reading ends on its own and Read gets focus back.
      await press(tester, LogicalKeyboardKey.enter);
      expect(_focusedIn<MessageActionStop>(), isNotNull);
      voice.finish();
      await tester.pump();
      expect(_focusedIn<ReadAloudButton>(), isNotNull);
      expect(_focusedIn<MessageActionStop>(), isNull);
      await press(tester, LogicalKeyboardKey.enter);
      expect(retries, 0);
      expect(find.byType(MessageActionStop), findsOneWidget);

      // The row's order is unchanged: Tab from the Stop reaches Share.
      await press(tester, LogicalKeyboardKey.tab);
      expect(_focusedIn<MessageActionButton>()?.label, 'Share');
    });

    testWidgets('Focus elsewhere stays put when Read becomes its Stop', (
      tester,
    ) async {
      await pumpReplyRow(tester);
      for (var i = 0; i < 2; i++) {
        await press(tester, LogicalKeyboardKey.tab);
      }
      final retry = FocusManager.instance.primaryFocus;
      expect(
        _focusedIn<MessageActionButton>()?.label,
        'Retry',
        reason: 'Tab reached Retry',
      );

      // Reading starts without the keyboard (a tap, or auto-read).
      await voice.toggle('reply', 'Read this');
      await tester.pump();
      expect(find.byType(MessageActionStop), findsOneWidget);
      expect(FocusManager.instance.primaryFocus, retry);
      voice.finish();
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, retry);
    });

    testWidgets('An icon action and its CircleStopButton keep focus too', (
      tester,
    ) async {
      var working = false;
      late StateSetter setWorking;
      await tester.pumpWidget(
        l10nHost(
          scaffold: true,
          StatefulBuilder(
            builder: (context, setState) {
              setWorking = setState;
              return Row(
                children: [
                  IconButton(
                    tooltip: 'Before',
                    icon: const Icon(AppIcons.copy),
                    onPressed: () {},
                  ),
                  StopFocusHandoff(
                    child: working
                        ? CircleStopButton.forIcon(
                            iconSize: 20,
                            onStop: () => setState(() => working = false),
                          )
                        : IconButton(
                            tooltip: 'Recheck',
                            icon: const Icon(AppIcons.retry),
                            onPressed: () => setState(() => working = true),
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      );
      await press(tester, LogicalKeyboardKey.tab);
      await press(tester, LogicalKeyboardKey.tab);
      expect(_focusedIn<IconButton>()?.tooltip, 'Recheck');

      await press(tester, LogicalKeyboardKey.enter);
      expect(_focusedIn<CircleStopButton>(), isNotNull);

      // The work ends by itself: focus returns to Recheck.
      setWorking(() => working = false);
      await tester.pump();
      expect(_focusedIn<IconButton>()?.tooltip, 'Recheck');
    });

    testWidgets('A row sharing one Stop gives focus back to the action used', (
      tester,
    ) async {
      // Scribe's Rewrite row: three actions, then one full-width Stop.
      var working = false;
      await tester.pumpWidget(
        l10nHost(
          scaffold: true,
          StatefulBuilder(
            builder: (context, setState) => StopFocusHandoff(
              child: working
                  ? FilledButton.icon(
                      style: LabeledStop.style(context),
                      onPressed: () => setState(() => working = false),
                      icon: LabeledStop.icon(context),
                      label: Text(LabeledStop.label(context)),
                    )
                  : Row(
                      children: [
                        for (final label in ['Refine', 'Elaborate', 'Shorten'])
                          FilledButton(
                            onPressed: () => setState(() => working = true),
                            child: Text(label),
                          ),
                      ],
                    ),
            ),
          ),
        ),
      );
      await press(tester, LogicalKeyboardKey.tab);
      await press(tester, LogicalKeyboardKey.tab);
      expect(_focusedText(), 'Elaborate');
      await press(tester, LogicalKeyboardKey.enter);
      expect(_focusedText(), 'Stop');
      await press(tester, LogicalKeyboardKey.enter);
      expect(find.text('Stop'), findsNothing);
      expect(_focusedText(), 'Elaborate');
    });

    testWidgets('Test connection hands focus to its Stop and back', (
      tester,
    ) async {
      var busy = false;
      await tester.pumpWidget(
        l10nHost(
          scaffold: true,
          StatefulBuilder(
            builder: (context, setState) => Center(
              child: ConnectionTestAction(
                busy: busy,
                onTest: () => setState(() => busy = true),
                onStop: () => setState(() => busy = false),
              ),
            ),
          ),
        ),
      );
      await press(tester, LogicalKeyboardKey.tab);
      expect(_focusedText(), 'Test connection');
      // The hidden button stays mounted, but can't keep the focus.
      await press(tester, LogicalKeyboardKey.enter);
      expect(_focusedText(), 'Stop');
      await press(tester, LogicalKeyboardKey.enter);
      expect(busy, isFalse);
      expect(_focusedText(), 'Test connection');
    });
  });

  // XC-39: the chips are a Tooltip round a bare InkWell, so a screen reader
  // heard only the label, while the IconButtons beside them say "button".
  testWidgets('XC-39 every message action chip is announced as a button', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      l10nHost(
        scaffold: true,
        MessageActions(
          children: [
            const CopyButton(text: 'a reply'),
            const SaveToFileButton(text: 'a reply', suggestedName: 'reply.txt'),
            MessageActionButton(
              icon: AppIcons.retry,
              label: 'Retry',
              onPressed: () {},
            ),
            MessageActionButton(
              icon: AppIcons.readAloud,
              label: 'Auto-read',
              active: true,
              onPressed: () {},
            ),
            MessageActionStop(onStop: () {}),
          ],
        ),
      ),
    );
    // The chip's own node: the Tooltip's widget sits above it.
    SemanticsNode chip(String name) => tester.getSemantics(
      find.descendant(of: findTooltip(name), matching: find.byType(InkWell)),
    );
    for (final name in ['Copy', 'Save', 'Retry', 'Stop']) {
      expect(
        chip(name),
        matchesSemantics(
          tooltip: name,
          isButton: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
        reason: name,
      );
    }
    expect(
      chip('Auto-read'),
      isSemantics(
        tooltip: 'Auto-read',
        isButton: true,
        hasToggledState: true,
        isToggled: true,
      ),
    );
    semantics.dispose();
  });

  // REG-193: the corners were always 2 px, so the 15 px Stop's 4 px square
  // was a dot.
  group('REG-193 the Stop paints a square', () {
    testWidgets('the 15 px Stop fills its square, not a dot', (tester) async {
      addTearDown(tester.view.reset);
      for (final dpr in [1.0, 2.0]) {
        tester.view.devicePixelRatio = dpr;
        final key = GlobalKey();
        await tester.pumpWidget(
          l10nHost(
            scaffold: true,
            Center(
              child: RepaintBoundary(
                key: key,
                child: const StopGlyph(
                  size: kMessageActionIconSize,
                  spinning: false,
                ),
              ),
            ),
          ),
        );
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(key),
        );
        final (width, rgba) = (await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: dpr);
          final data = await image.toByteData();
          final width = image.width;
          image.dispose();
          return (width, data!);
        }))!;
        List<int> at(int x, int y) => [
          for (var c = 0; c < 3; c++) rgba.getUint8((y * width + x) * 4 + c),
        ];
        // The square is the mark's colour in the middle, its edges on the
        // pixel grid, the fill just outside.
        final mid = width ~/ 2;
        final mark = at(mid, mid);
        bool isMark(int x, int y) => [
          for (var c = 0; c < 3; c++) (at(x, y)[c] - mark[c]).abs(),
        ].every((d) => d <= 2);
        var left = mid, right = mid, top = mid, bottom = mid;
        while (isMark(left - 1, mid)) {
          left--;
        }
        while (isMark(right + 1, mid)) {
          right++;
        }
        while (isMark(mid, top - 1)) {
          top--;
        }
        while (isMark(mid, bottom + 1)) {
          bottom++;
        }
        final fill = at(left - 1, mid);
        var channel = 0;
        for (var c = 1; c < 3; c++) {
          if ((mark[c] - fill[c]).abs() >
              (mark[channel] - fill[channel]).abs()) {
            channel = c;
          }
        }
        var covered = 0.0;
        for (var y = top; y <= bottom; y++) {
          for (var x = left; x <= right; x++) {
            covered +=
                (at(x, y)[channel] - fill[channel]) /
                (mark[channel] - fill[channel]);
          }
        }
        final side = right - left + 1;
        expect(bottom - top + 1, side, reason: '${dpr}x');
        expect(side, greaterThanOrEqualTo(4), reason: '${dpr}x');
        // A dot covers π/4 (79 %) of its box; slightly rounded corners, 95 %.
        expect(covered / (side * side), greaterThan(0.9), reason: '${dpr}x');
      }
    });

    testWidgets('the corners are about 22 % of the side, at least 1 px', (
      tester,
    ) async {
      addTearDown(tester.view.reset);
      for (final dpr in [1.0, 1.5, 2.0, 3.0]) {
        tester.view.devicePixelRatio = dpr;
        for (final size in [15.0, 18.0, 20.0, 24.0, 34.0, 40.0]) {
          await tester.pumpWidget(
            l10nHost(
              scaffold: true,
              Center(child: StopGlyph(size: size, spinning: false)),
            ),
          );
          final canvas = _SquareCanvas();
          tester
              .widget<CustomPaint>(
                find.descendant(
                  of: find.byType(StopGlyph),
                  matching: find.byType(CustomPaint),
                ),
              )
              .painter!
              .paint(canvas, Size.square(size));
          // In device pixels: the painter draws on the device's pixel grid.
          final square = canvas.squares.single;
          final where = '$size px at ${dpr}x';
          expect(square.width, greaterThanOrEqualTo(4), reason: where);
          expect(
            square.tlRadiusX,
            moreOrLessEquals(math.max(1, square.width * 0.22)),
            reason: where,
          );
        }
      }
    });
  });
}

/// Records the Stop's square; every other call is ignored.
class _SquareCanvas implements Canvas {
  final squares = <RRect>[];

  @override
  Float64List getTransform() => Matrix4.identity().storage;

  @override
  void drawRRect(RRect rrect, Paint paint) => squares.add(rrect);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
