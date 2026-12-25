import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Settings extends SettingsRepo {
  _Settings(super.database);
  Completer<String?>? modelGate;
  @override
  Future<String?> getString(String key) =>
      key == 'translate.modelRef' && modelGate != null
      ? modelGate!.future
      : super.getString(key);
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

class _PendingModel extends TranslateModelRefNotifier {
  @override
  String? build() => null;
}

class _Run {
  _Run(this.source, this.cancel);
  final String source;
  final LlmCancelToken cancel;
  final result = Completer<String>();
}

class _Llm implements LlmService {
  final runs = <_Run>[];
  String? partial;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    final run = _Run(request.messages.last.text, cancel!);
    runs.add(run);
    if (partial case final text?) yield TextDelta(text);
    // Deliberately ignore cancellation: the owner must discard late services.
    yield TextDelta(await run.result.future);
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HttpLlm implements LlmService {
  _HttpLlm(this.adapter, this.credentials);
  final OpenAiAdapter adapter;
  final ProviderCredentials credentials;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) => adapter.streamChat(
    LlmRequest(messages: request.messages, modelApiName: 'test'),
    credentials,
    cancelToken: cancel!.dioToken,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Speech implements SpeechService {
  Completer<SpeechAvailability>? availabilityGate;
  Completer<bool>? permissionGate;
  final events = StreamController<SttEvent>.broadcast();
  int listens = 0;
  int cancellations = 0;
  int stops = 0;
  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async =>
      availabilityGate?.future ??
      (permissionGate != null && !permissionGate!.isCompleted
          ? const SpeechAvailability.unavailable(SpeechRemedy.grantPermission)
          : const SpeechAvailability.available('test'));
  @override
  Future<bool> requestMicPermission() async => permissionGate?.future ?? true;
  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    listens++;
    return SpeechInputSession(
      events: events.stream,
      stop: () async {
        stops++;
      },
      cancel: () async {
        cancellations++;
      },
      pause: () async {},
      resume: () async {},
      onSetLanguage: (_) async {},
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase database;
  late ProviderContainer container;
  late _Settings settings;
  late _Llm llm;
  late _Speech speech;
  late TranslateController controller;

  ProviderContainer host({bool pendingModel = false, LlmService? service}) =>
      ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(database),
          settingsRepoProvider.overrideWithValue(settings),
          translateModelRefProvider.overrideWith(
            pendingModel ? _PendingModel.new : _Model.new,
          ),
          llmServiceProvider.overrideWithValue(service ?? llm),
          speechServiceProvider.overrideWithValue(speech),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.checking()),
          ),
        ],
      );
  setUp(() async {
    database = AppDatabase(NativeDatabase.memory());
    settings = _Settings(database);
    llm = _Llm();
    speech = _Speech();
    container = host();
    controller = container.read(translateControllerProvider.notifier);
    await pumpEventQueue();
  });
  tearDown(() async {
    for (final run in llm.runs) {
      if (!run.result.isCompleted) run.result.complete('');
    }
    await pumpEventQueue();
    container.dispose();
    await speech.events.close();
    await database.close();
  });
  TranslationEntry entry(String id) => container
      .read(translateControllerProvider)
      .entries
      .firstWhere((entry) => entry.id == id);

  test(
    'parallel cards keep separate handles and Stop retains partial output',
    () async {
      llm.partial = 'partial';
      controller.setSourceText('initial', 'A');
      controller.addEntry();
      final secondId = container
          .read(translateControllerProvider)
          .entries
          .last
          .id;
      controller.setSourceText(secondId, 'B');
      final a = controller.translate('initial');
      final b = controller.translate(secondId);
      await pumpEventQueue();
      expect(llm.runs.length, 2);
      expect(llm.runs.map((run) => run.cancel.isCancelled), [false, false]);
      controller.cancelText('initial');
      expect(llm.runs.first.cancel.isCancelled, isTrue);
      expect(llm.runs.last.cancel.isCancelled, isFalse);
      llm.runs.first.result.complete('late A');
      llm.runs.last.result.complete(' B');
      await Future.wait([a, b]);
      expect(entry('initial').translation, 'partial');
      expect(entry('initial').phase, TranslatePhase.idle);
      expect(entry(secondId).translation, 'partial B');
      expect(entry(secondId).phase, TranslatePhase.done);
    },
  );

  test(
    'old completion cannot overwrite or disarm a replacement request',
    () async {
      controller.setSourceText('initial', 'old');
      final old = controller.translate('initial');
      await pumpEventQueue();
      controller.setSourceText('initial', 'replacement');
      final replacement = controller.translate('initial');
      await pumpEventQueue();
      expect(llm.runs.first.cancel.isCancelled, isTrue);
      llm.runs.first.result.complete('obsolete');
      await old;
      expect(entry('initial').phase, TranslatePhase.working);
      expect(entry('initial').translation, isEmpty);
      controller.cancelText('initial');
      expect(llm.runs.last.cancel.isCancelled, isTrue);
      llm.runs.last.result.complete('late replacement');
      await replacement;
      expect(entry('initial').phase, TranslatePhase.idle);
      expect(entry('initial').translation, isEmpty);
    },
  );

  test(
    'owner disposal cancels all parallel requests and rejects late completion',
    () async {
      controller.setSourceText('initial', 'A');
      controller.addEntry();
      final secondId = container
          .read(translateControllerProvider)
          .entries
          .last
          .id;
      controller.setSourceText(secondId, 'B');
      final runs = [
        controller.translate('initial'),
        controller.translate(secondId),
      ];
      await pumpEventQueue();
      container.dispose();
      expect(llm.runs.every((run) => run.cancel.isCancelled), isTrue);
      for (final run in llm.runs) {
        run.result.complete('late result');
      }
      await Future.wait(runs);
    },
  );

  testWidgets(
    'run arrow is grey when empty and blue before and after completion',
    (tester) async {
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      final arrow = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Translate',
      );
      expect(tester.widget<IconButton>(arrow).onPressed, isNull);
      await tester.enterText(
        find
            .byWidgetPredicate(
              (widget) => widget is TextField && widget.maxLines == null,
            )
            .first,
        'source',
      );
      await tester.pump();
      final enabled = tester.widget<IconButton>(arrow);
      final scheme = Theme.of(tester.element(arrow)).colorScheme;
      expect(enabled.onPressed, isNotNull);
      expect(enabled.style!.backgroundColor!.resolve({}), scheme.primary);
      await tester.tap(arrow);
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump();
      expect(arrow, findsNothing);
      expect(find.byType(CircleStopButton), findsOneWidget);
      llm.runs.single.result.complete('translated');
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump();
      expect(find.byType(CircleStopButton), findsNothing);
      expect(tester.widget<IconButton>(arrow).onPressed, isNotNull);
      expect(
        tester.widget<IconButton>(arrow).style!.backgroundColor!.resolve({}),
        scheme.primary,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'text preparation swaps arrow for Stop and cannot start after cancellation',
    (tester) async {
      container.dispose();
      settings.modelGate = Completer<String?>();
      container = host(pendingModel: true);
      controller = container.read(translateControllerProvider.notifier);
      await tester.runAsync(() => pumpEventQueue());
      controller.setSourceText('initial', 'source');
      final run = controller.translate('initial');
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen()),
      );
      final stop = find.byType(CircleStopButton);
      expect(stop, findsOneWidget);
      expect(tester.widget<CircleStopButton>(stop).diameter, 34);
      expect(findTooltip('Translate'), findsNothing);
      final center = tester.getCenter(stop);
      await tester.tap(findTooltip('Stop'));
      settings.modelGate!.complete('p/m');
      await tester.runAsync(() => run);
      expect(llm.runs, isEmpty);
      expect(entry('initial').phase, TranslatePhase.idle);
      expect(entry('initial').error, isNull);
      await tester.pump();
      expect(stop, findsNothing);
      expect(tester.getCenter(findTooltip('Translate')), center);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('stopped partial translation restores the same blue run arrow', (
    tester,
  ) async {
    llm.partial = 'partial';
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    controller.setSourceText('initial', 'source');
    await tester.pump();
    final arrow = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == 'Translate',
    );
    final center = tester.getCenter(arrow);
    final paintedArrow = find.descendant(
      of: arrow,
      matching: find.byType(Material),
    );
    final arrowSize = tester.getSize(paintedArrow.first);
    final run = controller.translate('initial');
    await tester.pump();
    final stop = find.byType(CircleStopButton);
    expect(tester.getCenter(stop), center);
    expect(tester.widget<CircleStopButton>(stop).diameter, arrowSize.width);
    expect(arrow, findsNothing);
    await tester.tap(findTooltip('Stop'));
    llm.runs.single.result.complete('discarded late text');
    await tester.runAsync(() => run);
    await tester.pump();
    expect(entry('initial').translation, 'partial');
    final retry = tester.widget<IconButton>(
      find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Translate',
      ),
    );
    expect(retry.onPressed, isNotNull);
    expect(tester.getCenter(arrow), center);
    expect(stop, findsNothing);
    final scheme = Theme.of(tester.element(arrow)).colorScheme;
    expect(retry.style!.backgroundColor!.resolve({}), scheme.primary);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('dictation swaps only the microphone and restores it on Stop', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    final mic = findTooltip('Voice input');
    final center = tester.getCenter(mic);
    await tester.tap(mic);
    await tester.runAsync(() => pumpEventQueue());
    await tester.pump();
    final stop = find.byType(CircleStopButton);
    expect(stop, findsOneWidget);
    expect(mic, findsNothing);
    expect(tester.getCenter(stop), center);
    expect(tester.widget<CircleStopButton>(stop).diameter, kGlyphStopDiameter);
    expect(tester.widget<CircleStopButton>(stop).spinning, isFalse);
    // A Stop takes the style of the buttons beside it (owner, 2026-11-23):
    // here bare icons, so no disc, unlike dictation's row in Chat and Draw.
    expect(tester.widget<CircleStopButton>(stop).disc, isNull);
    expect(tester.widget<CircleStopButton>(stop).discSide, isNull);
    final camera = find.ancestor(
      of: findTooltip('Choose image'),
      matching: find.byType(IconButton),
    );
    expect(
      tester.widget<IconButton>(camera.first).style?.backgroundColor,
      isNull,
    );
    expect(findTooltip('Translate'), findsOneWidget);
    await tester.tap(stop);
    expect(speech.stops, 1);
    // Deliberate Stop keeps ownership until the recognizer commits its final.
    speech.events.add(const SttFinal('final transcript'));
    await tester.pump();
    expect(container.read(translateControllerProvider).listening, isFalse);
    expect(entry('initial').source, 'final transcript');
    expect(stop, findsNothing);
    expect(tester.getCenter(mic), center);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'hidden Translate continues model work but cancels its microphone',
    (tester) async {
      final visible = ValueNotifier(true);
      addTearDown(visible.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          ValueListenableBuilder<bool>(
            valueListenable: visible,
            builder: (context, enabled, _) =>
                TickerMode(enabled: enabled, child: const TranslateScreen()),
          ),
        ),
      );
      controller.setSourceText('initial', 'source');
      final run = controller.translate('initial');
      await tester.pump();
      await controller.startDictation('initial');
      speech.events.add(const SttPartial('visible draft'));
      await tester.pump();
      visible.value = false;
      await tester.pump();
      expect(speech.cancellations, 1);
      expect(container.read(translateControllerProvider).listening, isFalse);
      expect(llm.runs.single.cancel.isCancelled, isFalse);
      speech.events.add(const SttFinal('hidden dictation must not land'));
      llm.runs.single.result.complete('background translation');
      await tester.runAsync(() => run);
      expect(entry('initial').source, 'visible draft');
      expect(entry('initial').translation, 'background translation');
      visible.value = true;
      await tester.pump();
      expect(find.text('background translation'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final phase in ['availability', 'permission']) {
    test(
      'dictation cancellation during $phase cannot open a late session',
      () async {
        final gate = Completer<SpeechAvailability>();
        final permission = Completer<bool>();
        if (phase == 'availability') {
          speech.availabilityGate = gate;
        } else {
          speech.permissionGate = permission;
        }
        controller.setSourceText('initial', 'keep my text');
        final start = controller.startDictation('initial');
        await pumpEventQueue();
        expect(container.read(translateControllerProvider).listening, isTrue);
        await controller.stopDictation();
        if (phase == 'availability') {
          gate.complete(const SpeechAvailability.available('test'));
        } else {
          permission.complete(true);
        }
        await start;
        expect(speech.listens, 0);
        expect(entry('initial').source, 'keep my text');
        expect(container.read(translateControllerProvider).listening, isFalse);
      },
    );
  }

  test(
    'silent input teardown cancels immediately without clearing a replacement session',
    () async {
      await controller.startDictation('initial');
      controller.cancelHiddenDictation();
      expect(speech.cancellations, 1);
      // Claim the replacement before the retained-state reset microtask runs.
      final replacement = controller.startDictation('initial');
      await replacement;
      await pumpEventQueue();
      expect(speech.listens, 2);
      expect(container.read(translateControllerProvider).listening, isTrue);
      expect(speech.cancellations, 1);
    },
  );

  test(
    'clearing dictated card releases its session and rejects the late final',
    () async {
      await controller.startDictation('initial');
      speech.events.add(const SttPartial('draft'));
      await pumpEventQueue();
      controller.clearEntry('initial');
      speech.events.add(const SttFinal('late final'));
      await pumpEventQueue();
      expect(speech.cancellations, 1);
      expect(entry('initial').source, isEmpty);
      expect(container.read(translateControllerProvider).listening, isFalse);
    },
  );

  test(
    'dictation that ends with no text leaves the input card, not an empty card',
    () async {
      await controller.startDictation('initial');
      speech.events.add(const SttPartial('uh'));
      await pumpEventQueue();
      // The first words placed the input card.
      expect(isBlankCard(entry('initial')), isFalse);
      speech.events.add(const SttFinal(''));
      await pumpEventQueue();
      expect(container.read(translateControllerProvider).listening, isFalse);
      expect(
        container.read(translateControllerProvider).entries.single.id,
        'initial',
      );
      expect(isBlankCard(entry('initial')), isTrue);
    },
  );

  test(
    'typed dictation error event retains its original network remedy',
    () async {
      await controller.startDictation('initial');
      speech.events.add(
        const SttError(
          'private provider detail',
          permanent: true,
          cause: SocketException('connection failed'),
        ),
      );
      await pumpEventQueue();
      expect(
        container.read(notificationServiceProvider).last.message,
        container.read(appLocalizationsProvider).errorNetwork,
      );
      expect(container.read(translateControllerProvider).listening, isFalse);
      expect(speech.cancellations, 1);
    },
  );

  testWidgets('Translate requests continue when its screen is removed', (
    tester,
  ) async {
    llm.partial = 'partial';
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    controller.setSourceText('initial', 'source');
    // Started (and finished below) in runAsync, so the run and the fake
    // service's completer live in the real zone: a fake-async future completes
    // only when the test pumps, never inside runAsync.
    late Future<void> run;
    await tester.runAsync(() async {
      run = controller.translate('initial');
      await pumpEventQueue();
    });
    await tester.pump();
    expect(llm.runs.single.cancel.isCancelled, isFalse);
    // A Translate page pushed over the Tools hub is removed when it is left.
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
    expect(llm.runs.single.cancel.isCancelled, isFalse);
    expect(entry('initial').phase, TranslatePhase.working);
    String? saved;
    await tester.runAsync(() async {
      llm.runs.single.result.complete('after leaving');
      await run;
      await pumpEventQueue();
      saved = await settings.getString('translate.history');
    });
    expect(entry('initial').phase, TranslatePhase.done);
    expect(entry('initial').translation, 'partialafter leaving');
    expect(saved, contains('partialafter leaving'));
  });

  test(
    'Translate Stop cancels an actual pending OpenAI HTTP request',
    () async {
      // The widget binding installs a fake HTTP client that returns 400 before
      // loopback is reached. This test needs the real socket transport.
      final previousHttp = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previousHttp);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final arrived = Completer<void>();
      final cancelled = Completer<void>();
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onError: (error, handler) {
              if (error.type == DioExceptionType.cancel &&
                  !cancelled.isCompleted) {
                cancelled.complete();
              }
              handler.next(error);
            },
          ),
        );
      server.listen((request) {
        if (!arrived.isCompleted) arrived.complete();
      });
      try {
        container.dispose();
        container = host(
          service: _HttpLlm(
            OpenAiAdapter(dio: dio),
            ProviderCredentials(
              apiKey: 'test',
              baseUrl: 'http://127.0.0.1:${server.port}',
            ),
          ),
        );
        controller = container.read(translateControllerProvider.notifier);
        await pumpEventQueue();
        controller.setSourceText('initial', 'source');
        final run = controller.translate('initial');
        await arrived.future.timeout(const Duration(seconds: 5));
        controller.cancelText('initial');
        await cancelled.future.timeout(const Duration(seconds: 5));
        await run.timeout(const Duration(seconds: 5));
        expect(entry('initial').phase, TranslatePhase.idle);
        expect(entry('initial').error, isNull);
        expect(entry('initial').translation, isEmpty);
      } finally {
        dio.close(force: true);
        await server.close(force: true);
      }
    },
  );
}
