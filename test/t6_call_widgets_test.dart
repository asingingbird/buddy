import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _CallSpy call;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    call = _CallSpy();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callProvider.overrideWith(() => call),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> pump(WidgetTester tester, {String? language}) async {
    await tester.binding.setSurfaceSize(const Size(600, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(container, CallScreen(language: language)),
    );
    await tester.pump(const Duration(milliseconds: 500));
  }

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets('Mute exposes forwarding-only hint in ${locale.languageCode}', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        call.initial = const CallState(phase: CallPhase.speaking, muted: true);
        await tester.binding.setSurfaceSize(const Size(600, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          l10nProviderHost(container, const CallScreen(), locale: locale),
        );
        await tester.pump(const Duration(milliseconds: 500));
        final l10n = AppLocalizations.of(
          tester.element(find.byType(CallScreen)),
        );
        final hint = find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.hint == l10n.callMuteHint,
        );
        expect(hint, findsOneWidget);
        expect(
          find.descendant(of: hint, matching: find.text(l10n.callUnmute)),
          findsOneWidget,
        );
        expect(
          tester.getSemantics(hint).getSemanticsData().hint,
          contains(l10n.callMuteHint),
        );
        expect(
          l10n.callMuteHint,
          contains(
            locale.languageCode == 'en'
                ? 'tutor playback continues'
                : '老师的声音会继续播放',
          ),
        );
      } finally {
        semantics.dispose();
      }
    });
  }

  testWidgets('Call graphics stay fixed as UI and OS text sizing changes', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(600, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    double? smallLabelHeight;
    Size? initialCircle;
    Size? initialSquare;
    double? initialIcon;
    for (final size in [10.0, 20.0]) {
      for (final scale in [1.0, 2.0]) {
        final spy = _CallSpy()
          ..initial = const CallState(phase: CallPhase.listening);
        final scope = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            callProvider.overrideWith(() => spy),
            uiTextSizeProvider.overrideWith(() => _FixedTextSize(size)),
          ],
        );
        addTearDown(scope.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            scope,
            MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: const CallScreen(),
            ),
            theme: l10nTheme(themeSize: size),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        final circle = find.byWidgetPredicate(
          (widget) => widget.runtimeType.toString() == '_PhaseIndicator',
        );
        final circleSize = tester.getSize(circle);
        initialCircle ??= circleSize;
        expect(circleSize, initialCircle);
        final square = find.ancestor(
          of: find.byIcon(Icons.tune),
          matching: find.byType(InkWell),
        );
        final squareSize = tester.getSize(square);
        initialSquare ??= squareSize;
        expect(squareSize, initialSquare);
        final iconSize = tester.widget<Icon>(find.byIcon(Icons.tune)).size;
        initialIcon ??= iconSize;
        expect(iconSize, initialIcon);
        final label = tester.widget<Text>(find.text('Options'));
        expect(label.style!.fontSize, size);
        final labelHeight = tester.getSize(find.text('Options')).height;
        smallLabelHeight ??= labelHeight;
        if (size == 20 && scale == 2) {
          expect(labelHeight, greaterThan(smallLabelHeight));
        }
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets(
    'a control button highlights only its own square, not its label',
    (tester) async {
      call.initial = const CallState(phase: CallPhase.listening);
      await pump(tester);

      final label = tester.getRect(find.text('Options'));
      final ink = tester.getRect(
        find.ancestor(
          of: find.byIcon(Icons.tune),
          matching: find.byType(InkWell),
        ),
      );
      expect(
        ink.bottom,
        lessThanOrEqualTo(label.top),
        reason: 'the press highlight stops above the caption',
      );
      expect((ink.width - ink.height).abs(), lessThan(1), reason: 'square');
      final inkWell = tester.widget<InkWell>(
        find.ancestor(
          of: find.byIcon(Icons.tune),
          matching: find.byType(InkWell),
        ),
      );
      expect(
        inkWell.customBorder,
        isA<RoundedRectangleBorder>(),
        reason: 'the highlight follows the rounded square',
      );
    },
  );

  testWidgets('the Call phase circle highlight follows its circular shape', (
    tester,
  ) async {
    call.initial = const CallState(
      language: 'zh',
      turns: [CallTurn(id: 'saved', role: Role.user, text: '你好')],
    );
    await pump(tester);

    final inkWell = tester.widget<InkWell>(
      find.ancestor(
        of: findTooltip('Tap to start'),
        matching: find.byType(InkWell),
      ),
    );
    expect(
      inkWell.customBorder,
      isA<CircleBorder>(),
      reason: 'the press highlight on the phase indicator is circular',
    );
  });

  testWidgets(
    'the Call topic pill highlight follows its rounded rectangle shape',
    (tester) async {
      call.initial = const CallState(
        phase: CallPhase.idle,
        topics: [CallTopic(label: 'Cooking dinner', opener: 'Let us cook')],
      );
      await pump(tester);

      final inkWell = tester.widget<InkWell>(
        find.ancestor(
          of: find.text('Cooking dinner'),
          matching: find.byType(InkWell),
        ),
      );
      expect(
        inkWell.borderRadius,
        BorderRadius.circular(AppRadius.lg),
        reason:
            'the press highlight on the topic pill follows the rounded shape',
      );
    },
  );

  testWidgets('background topics and hints show no Stop over the circle', (
    tester,
  ) async {
    call.initial = const CallState(
      phase: CallPhase.listening,
      requestPending: true,
    );
    await pump(tester);
    expect(find.byType(CircleStopButton), findsNothing);
    expect(find.text('Stop'), findsNothing);
  });

  testWidgets(
    'continuing history keeps its language instead of the preference',
    (tester) async {
      call.initial = const CallState(
        language: 'zh',
        turns: [CallTurn(id: 'saved', role: Role.user, text: '你好')],
      );
      await pump(tester);

      await tester.tap(findTooltip('Tap to start'));
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pump();

      expect(call.starts, ['zh']);
    },
  );

  testWidgets('explicit language wins when continuing history', (tester) async {
    call.initial = const CallState(
      language: 'zh',
      turns: [CallTurn(id: 'saved', role: Role.user, text: '你好')],
    );
    await pump(tester, language: 'en');

    await tester.tap(findTooltip('Tap to start'));
    await tester.runAsync(() async {
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();

    expect(call.starts, ['en']);
  });

  testWidgets('autostart awaits the persisted language preference', (
    tester,
  ) async {
    await container.read(settingsRepoProvider).setString('call.language', 'zh');
    await pump(tester);
    await tester.runAsync(() async {
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();

    expect(call.starts, ['zh']);
  });

  testWidgets('the circle and controls stay centred while a call starts', (
    tester,
  ) async {
    // The transcript slot is empty while a call connects, so the controls'
    // column used to shrink to the control row and sit against the left
    // edge (a regression from 43ba4f9).
    call.initial = const CallState(phase: CallPhase.listening);
    await pump(tester);

    final screen = tester.getRect(find.byType(CallScreen));
    final circle = tester.getRect(
      find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_PhaseIndicator',
      ),
    );
    expect(circle.center.dx, closeTo(screen.center.dx, 1));
    final controls = tester.getRect(
      find
          .ancestor(of: find.text('Options'), matching: find.byType(Wrap))
          .first,
    );
    expect(controls.center.dx, closeTo(screen.center.dx, 1));
    expect(
      circle.width,
      lessThan(screen.width / 2),
      reason: 'the tap target stays the circle, not the full width',
    );
  });

  testWidgets('a connecting call does not display tap to start', (
    tester,
  ) async {
    call.initial = const CallState(phase: CallPhase.listening);
    await pump(tester);
    final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));

    expect(find.text(l10n.callEmptyHint), findsNothing);
  });

  testWidgets('disposing an active dictation button uses the cached service', (
    tester,
  ) async {
    final speech = _DictationSpy();
    final scope = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(speech),
      ],
    );
    final text = TextEditingController();
    addTearDown(text.dispose);
    addTearDown(scope.dispose);
    addTearDown(speech.events.close);
    await tester.pumpWidget(
      l10nProviderHost(
        scope,
        MicButton(controller: text, enabled: true),
        scaffold: true,
      ),
    );
    await tester.tap(find.byType(IconButton));
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink());

    expect(tester.takeException(), isNull);
    expect(speech.cancelled, 1);
  });
}

class _DictationSpy implements SpeechService {
  int cancelled = 0;
  final events = StreamController<SttEvent>.broadcast();
  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('test');
  @override
  Stream<SttEvent> listen({String? localeId, bool live = false}) =>
      events.stream;
  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) =>
      SpeechInputSession(
        events: listen(localeId: localeId, live: live),
        stop: () async {},
        cancel: cancelListening,
        pause: () async {},
        resume: () async {},
      );
  @override
  Future<void> cancelListening() async {
    cancelled++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CallSpy extends CallController {
  CallState initial = const CallState();
  final starts = <String>[];
  @override
  CallState build() => initial;

  @override
  Future<void> start({String language = 'en'}) async {
    starts.add(language);
    state = state.copyWith(language: language, phase: CallPhase.listening);
  }

  @override
  Future<void> stop({bool finalSave = true}) async {
    state = state.copyWith(phase: CallPhase.idle);
  }

  @override
  void mute() {
    state = state.copyWith(muted: true);
  }

  @override
  void unmute() {
    state = state.copyWith(muted: false);
  }
}

class _FixedTextSize extends UiTextSizeNotifier {
  _FixedTextSize(this.size);
  final double size;
  @override
  double build() => size;
}
