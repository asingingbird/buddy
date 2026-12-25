import 'dart:async';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Speech implements SpeechService {
  final available = Completer<SpeechAvailability>();
  final events = StreamController<SttEvent>.broadcast();
  int checks = 0;
  int listens = 0;
  int requests = 0;
  int cancellations = 0;
  int stops = 0;
  int pauses = 0;
  int resumes = 0;
  final languages = <String?>[];
  Completer<void>? languageGate;
  bool granted = true;
  SpeechAvailability? afterGrant;
  @override
  Future<bool> requestMicPermission() async {
    requests++;
    return granted;
  }

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) {
    checks++;
    if (checks > 1 && afterGrant != null) return Future.value(afterGrant);
    return available.future;
  }

  @override
  Stream<SttEvent> listen({String? localeId, bool live = false}) {
    listens++;
    return events.stream;
  }

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) =>
      SpeechInputSession(
        events: listen(localeId: localeId, live: live),
        stop: () async {
          stops++;
        },
        cancel: cancelListening,
        pause: () async {
          pauses++;
        },
        resume: () async {
          resumes++;
        },
        onSetLanguage: (locale) async {
          languages.add(locale);
          await languageGate?.future;
        },
      );

  @override
  Future<void> cancelListening() async {
    cancellations++;
  }

  @override
  Future<List<SttLocale>> sttLocales() async => const [
    SttLocale('en'),
    SttLocale('zh'),
  ];
  @override
  Future<String?> sttLocalePref() async => 'en';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final locale in ['en', 'zh']) {
    for (final panel in [false, true]) {
      testWidgets('warming mic is labelled and switches to live wave '
          'with equal recording controls ($locale, panel=$panel)', (
        tester,
      ) async {
        final speech = _Speech()
          ..available.complete(const SpeechAvailability.available('test'));
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final scope = ProviderContainer(
          overrides: [
            speechServiceProvider.overrideWithValue(speech),
            appDatabaseProvider.overrideWithValue(db),
          ],
        );
        final text = TextEditingController();
        addTearDown(scope.dispose);
        addTearDown(text.dispose);
        addTearDown(speech.events.close);
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(
          l10nProviderHost(
            scope,
            panel
                ? ChatInputBar(
                    controller: text,
                    sending: false,
                    canSend: true,
                    onSend: () {},
                    onStop: () {},
                    onAttach: () {},
                    pendingImages: const [],
                    onRemoveImage: (_) {},
                    onReplaceImage: (_, _) {},
                    canAttach: false,
                    onAttachDoc: () {},
                    pendingDocs: const [],
                    onRemoveDoc: (_) {},
                    canAttachDoc: false,
                    onCamera: () {},
                  )
                : MicButton(controller: text, enabled: true),
            locale: Locale(locale),
            theme: l10nTheme(),
            scaffold: true,
          ),
        );
        final l10n = await AppLocalizations.delegate.load(Locale(locale));
        await tester.tap(findTooltip(l10n.settingsVoiceVoiceInput));
        await tester.pump();
        speech.events.add(const SttStateChanged(SttListenState.preparing));
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byType(EqualizerIcon), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(findTooltip(l10n.voiceWarmingUp), findsOneWidget);
        expect(find.bySemanticsLabel(l10n.voiceWarmingUp), findsOneWidget);
        // Read once when focused: the label carries the status, so the
        // hover/long-press tooltip must not repeat it on the same node.
        final warming = tester.getSemantics(
          find.bySemanticsLabel(l10n.voiceWarmingUp),
        );
        expect(warming.tooltip, isEmpty);
        // Never announced by itself: the microphone already records, so a
        // screen reader speaking it would be dictated into the text (owner,
        // 2026-11-30, CALL-59.2 A).
        expect(
          warming.getSemanticsData().flagsCollection.isLiveRegion,
          isFalse,
          reason: 'the warming status is no live region while it records',
        );
        final spin = find.byType(CircularProgressIndicator);
        expect(tester.getSize(spin), const Size.square(32));
        Finder button(String tip) => find.ancestor(
          of: findTooltip(tip),
          matching: find.byType(IconButton),
        );
        Size paint(String tip) => tester.getSize(
          find
              .descendant(of: button(tip), matching: find.byType(Material))
              .first,
        );
        expect(tester.getSize(button(l10n.voicePause)), const Size.square(48));
        expect(tester.getSize(button(l10n.actionStop)), const Size.square(48));
        expect(paint(l10n.voicePause), const Size.square(32));
        expect(paint(l10n.actionStop), const Size.square(32));
        speech.events.add(const SttStateChanged(SttListenState.listening));
        await tester.pump();
        expect(find.byType(EqualizerIcon), findsOneWidget);
        expect(findTooltip(l10n.voiceWarmingUp), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        await tester.tap(findTooltip(l10n.actionStop));
        await tester.pump();
        expect(speech.stops, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        semantics.dispose();
      });
    }
  }

  for (final granted in [false, true]) {
    testWidgets(
      'permission tap requests once; grant rechecks missing key ($granted)',
      (tester) async {
        final speech = _Speech()
          ..granted = granted
          ..afterGrant = const SpeechAvailability.unavailable(
            SpeechRemedy.addCloudKey,
          );
        speech.available.complete(
          const SpeechAvailability.unavailable(SpeechRemedy.grantPermission),
        );
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final scope = ProviderContainer(
          overrides: [
            speechServiceProvider.overrideWithValue(speech),
            appDatabaseProvider.overrideWithValue(db),
          ],
        );
        final text = TextEditingController();
        addTearDown(scope.dispose);
        addTearDown(text.dispose);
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
        expect(speech.requests, 1);
        expect(speech.checks, granted ? 2 : 1);
        expect(speech.listens, 0);
        await tester.pump(const Duration(milliseconds: 300));
        expect(findTooltip('Dismiss'), findsOneWidget);
        if (!granted) {
          expect(
            find.text(
              'Voice input needs microphone permission. Enable it in system settings.',
            ),
            findsOneWidget,
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
  testWidgets('rapid taps start only one availability check and session', (
    tester,
  ) async {
    final speech = _Speech();
    final scope = ProviderContainer(
      overrides: [speechServiceProvider.overrideWithValue(speech)],
    );
    final text = TextEditingController();
    addTearDown(scope.dispose);
    addTearDown(text.dispose);
    addTearDown(speech.events.close);
    await tester.pumpWidget(
      l10nProviderHost(
        scope,
        MicButton(controller: text, enabled: true),
        scaffold: true,
      ),
    );

    await tester.tap(find.byType(IconButton));
    await tester.tap(find.byType(IconButton));
    speech.available.complete(const SpeechAvailability.available('test'));
    await tester.pump();

    expect(speech.checks, 1);
    expect(speech.listens, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('shared Stop during availability prevents microphone startup', (
    tester,
  ) async {
    final speech = _Speech();
    final scope = ProviderContainer(
      overrides: [speechServiceProvider.overrideWithValue(speech)],
    );
    final text = TextEditingController(text: 'keep this');
    addTearDown(scope.dispose);
    addTearDown(text.dispose);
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
    await tester.tap(findTooltip('Stop'));
    speech.available.complete(const SpeechAvailability.available('test'));
    await tester.pump();
    expect(speech.checks, 1);
    expect(speech.listens, 0);
    expect(text.text, 'keep this');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final active in [false, true]) {
    testWidgets(
      'hiding microphone cancels ${active ? 'capture' : 'pending availability'}',
      (tester) async {
        final speech = _Speech();
        if (active) {
          speech.available.complete(const SpeechAvailability.available('test'));
        }
        final scope = ProviderContainer(
          overrides: [speechServiceProvider.overrideWithValue(speech)],
        );
        final text = TextEditingController(text: 'typed');
        final visible = ValueNotifier(true);
        addTearDown(scope.dispose);
        addTearDown(text.dispose);
        addTearDown(visible.dispose);
        addTearDown(speech.events.close);
        await tester.pumpWidget(
          l10nProviderHost(
            scope,
            ValueListenableBuilder<bool>(
              valueListenable: visible,
              builder: (context, enabled, _) => TickerMode(
                enabled: enabled,
                child: MicButton(controller: text, enabled: true),
              ),
            ),
            scaffold: true,
          ),
        );
        await tester.tap(find.byType(IconButton));
        await tester.pump();
        if (active) {
          speech.events.add(const SttPartial('visible'));
          await tester.pump(const Duration(milliseconds: 100));
        }
        visible.value = false;
        await tester.pump();
        final retained = text.text;
        if (!active) {
          speech.available.complete(const SpeechAvailability.available('test'));
        }
        speech.events.add(const SttFinal('hidden final must be discarded'));
        await tester.pump(const Duration(milliseconds: 200));
        expect(speech.listens, active ? 1 : 0);
        expect(speech.cancellations, active ? 1 : 0);
        expect(text.text, retained);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final cancelDecode in [false, true]) {
    testWidgets(
      'final decode ${cancelDecode ? 'can be cancelled' : 'commits after deliberate Stop'}',
      (tester) async {
        final speech = _Speech()
          ..available.complete(const SpeechAvailability.available('test'));
        final scope = ProviderContainer(
          overrides: [speechServiceProvider.overrideWithValue(speech)],
        );
        final text = TextEditingController(text: 'typed');
        addTearDown(scope.dispose);
        addTearDown(text.dispose);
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
        speech.events.add(const SttStateChanged(SttListenState.listening));
        await tester.pump();
        expect(find.byType(EqualizerIcon), findsOneWidget);
        expect(
          tester.widget<EqualizerIcon>(find.byType(EqualizerIcon)).paused,
          isFalse,
        );
        final stop = find.byType(CircleStopButton);
        expect(
          tester.widget<CircleStopButton>(stop).diameter,
          kGlyphStopDiameter,
        );
        // As Translate's dictation Stop: a ring the size of the mic's icon in
        // the row's highlight, spinning while it records (owner, 2026-11-22;
        // until then a still ring the size of the highlight).
        final ring = tester.widget<StopGlyph>(
          find.descendant(of: stop, matching: find.byType(StopGlyph)),
        );
        expect(ring.size, kMicStopIconSize);
        expect(ring.spinning, isTrue);
        // On the grey, hairline-ringed disc Pause and Language have (owner,
        // 2026-11-23).
        ButtonStyle styleOf(Finder button) =>
            tester.widget<IconButton>(button).style!;
        final pauseStyle = styleOf(
          find
              .ancestor(
                of: findTooltip('Pause'),
                matching: find.byType(IconButton),
              )
              .first,
        );
        final stopStyle = styleOf(
          find.descendant(of: stop, matching: find.byType(IconButton)),
        );
        expect(stopStyle.backgroundColor?.resolve({}), isNotNull);
        expect(
          stopStyle.backgroundColor?.resolve({}),
          pauseStyle.backgroundColor?.resolve({}),
        );
        expect(stopStyle.side?.resolve({}), isNotNull);
        expect(stopStyle.side?.resolve({}), pauseStyle.side?.resolve({}));
        expect(findTooltip('Pause'), findsOneWidget);
        // Pause, Language and Stop sit in adjacent 48 px slots, the pitch of
        // the composer's attachment and mic buttons they line up with.
        Rect slot(String tooltip) => tester.getRect(
          find.ancestor(
            of: findTooltip(tooltip),
            matching: find.byType(IconButton),
          ),
        );
        final pause = slot('Pause');
        final language = slot('Recognition language');
        expect(
          tester
              .widget<MenuPickerField<String>>(
                find.byKey(const ValueKey('dictation-language')),
              )
              .semanticLabel,
          'Recognition language',
        );
        expect(pause.size, const Size(48, 48));
        expect(language.size, const Size(48, 48));
        expect(tester.getSize(stop), const Size(48, 48));
        expect(language.left, pause.right);
        expect(tester.getRect(stop).left, language.right);
        await tester.tap(findTooltip('Pause'));
        await tester.pump();
        expect(speech.pauses, 1);
        expect(
          tester.widget<EqualizerIcon>(find.byType(EqualizerIcon)).paused,
          isTrue,
        );
        await tester.tap(findTooltip('Stop'));
        await tester.pump();
        expect(find.byType(EqualizerIcon), findsNothing);
        expect(findTooltip('Pause'), findsNothing);
        expect(find.byKey(const ValueKey('dictation-language')), findsNothing);
        expect(speech.stops, 1);
        expect(findTooltip('Stop'), findsOneWidget);
        if (cancelDecode) await tester.tap(findTooltip('Stop'));
        speech.events.add(const SttFinal('final transcript'));
        speech.events.add(const SttStateChanged(SttListenState.done));
        await tester.pump();
        expect(text.text, cancelDecode ? 'typed' : 'typed final transcript');
        expect(speech.cancellations, 1);
        expect(find.byType(CircleStopButton), findsNothing);
        expect(find.byType(IconButton), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final wasPaused in [false, true]) {
    for (final mode in [
      'choose',
      'same',
      'dismiss',
      'leave',
      'applyThenLeave',
    ]) {
      testWidgets('language dropdown pause=$wasPaused mode=$mode', (
        tester,
      ) async {
        final speech = _Speech()
          ..available.complete(const SpeechAvailability.available('test'));
        final scope = ProviderContainer(
          overrides: [speechServiceProvider.overrideWithValue(speech)],
        );
        final text = TextEditingController();
        final controls = ValueNotifier<Widget?>(null);
        final navigator = GlobalKey<NavigatorState>();
        addTearDown(scope.dispose);
        addTearDown(text.dispose);
        addTearDown(controls.dispose);
        addTearDown(speech.events.close);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: MaterialApp(
              navigatorKey: navigator,
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: const Locale('en'),
              home: Scaffold(
                body: Column(
                  children: [
                    MicButton(
                      controller: text,
                      enabled: true,
                      controlsNotifier: controls,
                    ),
                    const Spacer(),
                    ValueListenableBuilder<Widget?>(
                      valueListenable: controls,
                      builder: (context, panel, _) =>
                          panel ?? const SizedBox.shrink(),
                    ),
                    const SizedBox(height: 30),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byType(IconButton));
        await tester.pump();
        if (wasPaused) {
          await tester.tap(findTooltip('Pause'));
          await tester.pump();
        }
        final trigger = findTooltip('Recognition language');
        final triggerTop = tester.getTopLeft(trigger).dy;
        await tester.tap(trigger);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(speech.pauses, 1);
        expect(speech.cancellations, 0);
        expect(
          tester.getBottomLeft(find.text('Chinese')).dy,
          lessThan(triggerTop),
        );
        if (mode == 'leave' || mode == 'applyThenLeave') {
          if (mode == 'applyThenLeave') {
            speech.languageGate = Completer<void>();
            await tester.tap(find.text('Chinese'));
            await tester.pump();
            expect(
              speech.resumes,
              0,
              reason: 'apply must finish before resume',
            );
          }
          navigator.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Away')),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pump();
          expect(speech.cancellations, 1);
          expect(find.byType(CompositedTransformFollower), findsNothing);
          expect(speech.languages, mode == 'leave' ? isEmpty : ['zh']);
          expect(speech.resumes, 0);
          navigator.currentState!.pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          // A fresh owner can start; old menu cleanup must not resume it.
          await tester.tap(find.byType(IconButton));
          await tester.pump();
          expect(speech.listens, 2);
          expect(speech.resumes, 0);
          if (mode == 'applyThenLeave') {
            await tester.tap(findTooltip('Recognition language'));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
            speech.languageGate!.complete();
            await tester.pump();
            expect(
              speech.resumes,
              0,
              reason: 'old completion must not resume the replacement owner',
            );
            expect(find.text('Chinese'), findsOneWidget);
          }
        } else {
          if (mode == 'dismiss') {
            await tester.tapAt(const Offset(10, 200));
          } else {
            await tester.tap(
              find.text(mode == 'same' ? 'English' : 'Chinese').last,
            );
          }
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(
            speech.languages,
            mode == 'dismiss' ? isEmpty : [mode == 'same' ? 'en' : 'zh'],
          );
          expect(speech.resumes, wasPaused ? 0 : 1);
          expect(speech.cancellations, 0);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}
