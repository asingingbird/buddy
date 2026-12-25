import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/features/call/turn_audio_seam.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'r2_d_call_support.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _PlaybackCall extends CallController {
  @override
  CallState build() => const CallState(
    phase: CallPhase.speaking,
    turns: [
      CallTurn(
        id: 'u',
        role: Role.user,
        text: 'Village',
        audioPath: 'u.wav',
        pronCritique: PronCritique(
          words: [
            PronWordNote(
              word: 'village',
              issue: PronIssue.unclear,
              detail: 'Speak clearly',
              how: 'Repeat',
            ),
          ],
          overall: 'Practice',
        ),
      ),
      CallTurn(id: 'a', role: Role.assistant, text: 'Try again'),
    ],
  );
  void phase(CallPhase phase) =>
      state = CallState(phase: phase, turns: state.turns);
}

class _Speech extends TestSpeech {
  _Speech(super.db);
  int resumed = 0;
  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    listens++;
    return SpeechInputSession(
      events: events.stream,
      stop: () async {},
      cancel: () async {
        cancelledInputs++;
      },
      pause: () async {},
      resume: () async {
        resumed++;
      },
    );
  }
}

class _PronRef extends CallPronModelRefNotifier {
  @override
  String? build() => 'test/pron';
}

class _NoReply extends CallReplyModelRefNotifier {
  @override
  String? build() => null;
}

class _Audio extends TurnAudioSeam {
  @override
  Future<String?> save(String turnId, List<int> pcm) async => '$turnId.wav';
  @override
  Future<Uint8List?> read(String audioRef) async => Uint8List(64);
  @override
  Future<void> delete(String audioRef) async {}
}

class _Llm extends TestLlm {
  int pronRequests = 0;
  bool fail = true;
  bool noFeedback = false;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    if (request.modelRef != 'test/pron') {
      yield* super.chat(request, cancel: cancel);
      return;
    }
    pronRequests++;
    if (fail) {
      yield const StreamError(
        LlmError(LlmErrorKind.authInvalid, 'revoked', httpStatus: 401),
      );
    } else {
      if (!noFeedback) {
        yield const TextDelta('{"score":80,"overall":"Clear","words":[]}');
      }
      yield const StreamDone(FinishReason.stop);
    }
  }
}

class _Harness {
  _Harness({bool noReply = false}) {
    speech = _Speech(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
        callRepoProvider.overrideWithValue(CallRepo(db)),
        speechServiceProvider.overrideWithValue(speech),
        llmServiceProvider.overrideWithValue(llm),
        callReplyModelRefProvider.overrideWith(
          noReply ? _NoReply.new : ReplyRef.new,
        ),
        callGrammarModelRefProvider.overrideWith(GrammarRef.new),
        callPronModelRefProvider.overrideWith(_PronRef.new),
        turnAudioSeamProvider.overrideWithValue(_Audio()),
      ],
    );
  }
  final db = AppDatabase(NativeDatabase.memory());
  final llm = _Llm();
  late final _Speech speech;
  late final ProviderContainer container;
  CallController get call => container.read(callProvider.notifier);
  CallState get state => container.read(callProvider);
}

Future<void> _dispose(WidgetTester tester, _Harness h) async {
  await tester.pumpWidget(const SizedBox());
  var done = false;
  final stopping = h.call.stop().whenComplete(() => done = true);
  for (var i = 0; i < 30 && !done; i++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
  }
  expect(done, isTrue, reason: 'speech cancellation and saving must finish');
  await stopping;
  await tester.runAsync(() async {
    h.container.dispose();
    await h.speech.events.close();
    await h.db.close();
  });
}

Future<void> _pump(
  WidgetTester tester,
  _Harness h, {
  ValueNotifier<bool>? visible,
}) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: h.container,
      child: MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Consumer(
          builder: (context, ref, _) {
            final turns = ref.watch(callProvider).turns;
            final bubbles = Scaffold(
              body: SingleChildScrollView(
                child: Column(
                  children: [for (final turn in turns) CallBubble(turn: turn)],
                ),
              ),
            );
            return visible == null
                ? bubbles
                : ValueListenableBuilder<bool>(
                    valueListenable: visible,
                    builder: (context, shown, _) => TickerMode(
                      enabled: shown,
                      child: Offstage(offstage: !shown, child: bubbles),
                    ),
                  );
          },
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
  }
}

void main() {
  testWidgets(
    'CALL-45.3 successful response without feedback clears saved failure',
    (tester) async {
      final h = _Harness();
      addTearDown(() => expect(tester.takeException(), isNull));
      addTearDown(() => _dispose(tester, h));
      await _pump(tester, h);
      await tester.runAsync(() => h.call.start());
      await _flush(tester);
      h.speech.events.add(SttFinal('Hello', pcm16k: List.filled(64, 0)));
      await _flush(tester);
      expect(find.byKey(const ValueKey('pronFailed')), findsOneWidget);
      h.llm
        ..fail = false
        ..noFeedback = true;
      await tester.tap(find.byKey(const ValueKey('pronFailed')));
      await _flush(tester);
      expect(find.byKey(const ValueKey('pronFailed')), findsNothing);
      expect(find.byKey(const ValueKey('pron')), findsNothing);
      late String session;
      await tester.runAsync(() async {
        final repo = h.container.read(callRepoProvider);
        session = (await repo.listSessions()).single.id;
        final row = (await repo.turnRowsFor(
          session,
        )).firstWhere((r) => r.role == 'user');
        expect(row.pronCritique, isNull);
      });
      final loading = h.call.loadSession(session);
      await _flush(tester);
      await loading;
      expect(find.byKey(const ValueKey('pronFailed')), findsNothing);
      expect(h.llm.pronRequests, 2);
    },
  );
  testWidgets(
    'IMP-37 refuses before greeting and listening without reply model',
    (tester) async {
      final h = _Harness(noReply: true);
      addTearDown(() => expect(tester.takeException(), isNull));
      addTearDown(() => _dispose(tester, h));
      await tester.runAsync(() => h.call.start());
      await _flush(tester);
      expect(h.state.phase, CallPhase.idle);
      expect(h.state.error, isNotNull);
      expect(h.speech.spoken, 0);
      expect(h.speech.listens, 0);
    },
  );

  testWidgets(
    'CALL-45.3 failure chip retries saved audio and clears on success',
    (tester) async {
      final h = _Harness();
      addTearDown(() => expect(tester.takeException(), isNull));
      addTearDown(() => _dispose(tester, h));
      await _pump(tester, h);
      await tester.runAsync(() => h.call.start());
      await _flush(tester);
      h.speech.events.add(
        SttFinal('I visit the village.', pcm16k: List.filled(64, 0)),
      );
      await _flush(tester);
      expect(find.byKey(const ValueKey('pronFailed')), findsOneWidget);
      expect(h.llm.pronRequests, 1);
      await tester.runAsync(() async {
        final repo = h.container.read(callRepoProvider);
        final sessions = await repo.listSessions();
        final rows = await repo.turnRowsFor(sessions.single.id);
        final failed = rows.firstWhere((r) => r.role == 'user');
        expect(jsonDecode(failed.pronCritique!)['attempts'], 1);
        final backupDb = AppDatabase(NativeDatabase.memory());
        final backupRepo = CallRepo(backupDb);
        for (final s in await repo.allSessionRows()) {
          await backupRepo.upsertSessionRow(s);
        }
        for (final r in await repo.allTurnRows()) {
          await backupRepo.upsertTurnRow(r);
        }
        expect(
          (await backupRepo.turnRowById(failed.id))!.pronCritique,
          failed.pronCritique,
        );
        expect(
          (await backupRepo.loadTurns(
            sessions.single.id,
          )).firstWhere((t) => t.role == Role.user).audioPath,
          isNotNull,
        );
        await backupDb.close();
      });
      h.llm.fail = false;
      await tester.tap(find.byKey(const ValueKey('pronFailed')));
      await _flush(tester);
      expect(h.llm.pronRequests, 2);
      expect(find.byKey(const ValueKey('pronFailed')), findsNothing);
      expect(find.byKey(const ValueKey('pron')), findsOneWidget);
    },
  );

  testWidgets(
    'CALL-45.7 Hear again unavailable during greeting, available after',
    (tester) async {
      final h = _Harness();
      addTearDown(() => expect(tester.takeException(), isNull));
      addTearDown(() => _dispose(tester, h));
      final greeting = StreamController<TtsEvent>();
      h.speech.heldSpeech = greeting.stream;
      await _pump(tester, h);
      await tester.runAsync(() => h.call.start());
      await _flush(tester);
      expect(h.state.phase, CallPhase.speaking);
      final hear = find.text('Hear again');
      expect(hear, findsOneWidget);
      final ink = tester.widget<InkWell>(
        find.ancestor(of: hear, matching: find.byType(InkWell)).first,
      );
      expect(ink.onTap, isNull);
      await tester.tap(hear);
      await _flush(tester);
      expect(h.speech.spoken, 1);
      unawaited(greeting.close());
      h.speech.heldSpeech = null;
      await _flush(tester);
      expect(h.state.phase, CallPhase.listening);
      await tester.tap(hear);
      await _flush(tester);
      expect(h.speech.spoken, 2);
    },
  );
  testWidgets(
    'CALL-45.4 hidden branch cancels Read and releases microphone hold',
    (tester) async {
      final h = _Harness();
      addTearDown(() => expect(tester.takeException(), isNull));
      addTearDown(() => _dispose(tester, h));
      final visible = ValueNotifier(true);
      addTearDown(visible.dispose);
      await tester.runAsync(() => h.call.start());
      await _flush(tester);
      var cancelled = false;
      final read = StreamController<TtsEvent>(
        onCancel: () {
          cancelled = true;
        },
      );
      h.speech.heldSpeech = read.stream;
      await _pump(tester, h, visible: visible);
      await tester.tap(find.text('Hear again'));
      await _flush(tester);
      final listens = h.speech.resumed;
      visible.value = false;
      await tester.pump();
      await _flush(tester);
      expect(cancelled, isTrue);
      expect(h.speech.resumed, greaterThan(listens));
      visible.value = true;
      await tester.pump();
      expect(find.text('Hear again'), findsOneWidget);
      unawaited(read.close());
    },
  );
  testWidgets('CALL-45.3 three total tries stay capped after reopening', (
    tester,
  ) async {
    final h = _Harness();
    addTearDown(() => expect(tester.takeException(), isNull));
    addTearDown(() => _dispose(tester, h));
    await tester.runAsync(() async {
      final repo = h.container.read(callRepoProvider);
      await repo.saveSession(
        sessionId: 'saved',
        language: 'en',
        turns: const [
          CallTurn(
            id: 'u',
            role: Role.user,
            text: 'Hello',
            audioPath: 'u.wav',
            reviewed: true,
          ),
        ],
      );
      final row = (await repo.turnRowsFor('saved')).single;
      await repo.upsertTurnRow(
        CallTurnRow(
          id: row.id,
          sessionId: row.sessionId,
          role: row.role,
          content: row.content,
          cancelled: row.cancelled,
          seq: row.seq,
          createdAt: row.createdAt,
          audioPath: row.audioPath,
          grammarAlternatives: row.grammarAlternatives,
          pronCritique:
              '{"error":"revoked","attempts":1,"modelRef":"test/pron"}',
        ),
      );
      await h.call.loadSession('saved');
    });
    await _pump(tester, h);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byKey(const ValueKey('pronFailed')));
      await _flush(tester);
    }
    expect(h.llm.pronRequests, 2);
    await tester.runAsync(() => h.call.loadSession('saved'));
    await _flush(tester);
    final chip = find.byKey(const ValueKey('pronFailed'));
    expect(chip, findsOneWidget);
    expect(
      tester
          .widget<InkWell>(
            find.descendant(of: chip, matching: find.byType(InkWell)),
          )
          .onTap,
      isNull,
    );
    await tester.tap(chip);
    await _flush(tester);
    expect(h.llm.pronRequests, 2);
    await tester.runAsync(() async {
      final raw =
          (await h.container.read(callRepoProvider).turnRowsFor('saved'))
              .single
              .pronCritique!;
      expect(jsonDecode(raw)['attempts'], 3);
    });
  });
  testWidgets(
    'CALL-45.7 Read Replay and word recordings expose disabled semantics',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() => tester.runAsync(db.close));
      final call = _PlaybackCall();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          callProvider.overrideWith(() => call),
        ],
      );
      addTearDown(c.dispose);
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => Column(
                    children: [
                      for (final turn in ref.watch(callProvider).turns)
                        CallBubble(turn: turn),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('pron')));
        await tester.pump();
        for (final label in ['Read', 'Replay', 'Hear again', 'US', 'UK']) {
          final finder = find.text(label);
          expect(finder, findsOneWidget);
          final ink = find
              .ancestor(of: finder, matching: find.byType(InkWell))
              .first;
          expect(tester.widget<InkWell>(ink).onTap, isNull);
          final node = tester.getSemantics(ink);
          expect(node.flagsCollection.isEnabled, Tristate.isFalse);
        }
        call.phase(CallPhase.thinking);
        await tester.pump();
        expect(
          tester
              .widget<InkWell>(
                find
                    .ancestor(
                      of: find.text('Read'),
                      matching: find.byType(InkWell),
                    )
                    .first,
              )
              .onTap,
          isNull,
        );
        call.phase(CallPhase.listening);
        await tester.pump();
        for (final label in ['Read', 'Replay', 'Hear again', 'US', 'UK']) {
          expect(
            tester
                .widget<InkWell>(
                  find
                      .ancestor(
                        of: find.text(label),
                        matching: find.byType(InkWell),
                      )
                      .first,
                )
                .onTap,
            isNotNull,
          );
        }
        await tester.pumpWidget(const SizedBox());
      } finally {
        semantics.dispose();
      }
    },
  );
  for (final hide in ['page', 'app']) {
    testWidgets('CALL-45.4 $hide stops Hear again; dialogs and menus do not', (
      tester,
    ) async {
      final h = _Harness();
      addTearDown(() => expect(tester.takeException(), isNull));
      addTearDown(() => _dispose(tester, h));
      await tester.runAsync(() => h.call.start());
      await _flush(tester);
      var cancelled = false;
      final read = StreamController<TtsEvent>(
        onCancel: () {
          cancelled = true;
        },
      );
      h.speech.heldSpeech = read.stream;
      await _pump(tester, h);
      await tester.tap(find.text('Hear again'));
      await _flush(tester);
      final context = tester.element(find.text('Hear again'));
      unawaited(
        showDialog<void>(
          context: context,
          builder: (_) => const AlertDialog(content: Text('Dialog')),
        ),
      );
      await tester.pumpAndSettle();
      expect(cancelled, isFalse);
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      unawaited(
        showMenu<void>(
          context: context,
          position: const RelativeRect.fromLTRB(10, 10, 10, 10),
          items: const [PopupMenuItem<void>(child: Text('Menu item'))],
        ),
      );
      await tester.pumpAndSettle();
      expect(cancelled, isFalse);
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      if (hide == 'page') {
        unawaited(
          Navigator.of(context).push<void>(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Other page')),
            ),
          ),
        );
        await tester.pumpAndSettle();
      } else {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
      }
      await _flush(tester);
      expect(cancelled, isTrue);
      if (hide == 'app') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
      unawaited(read.close());
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('CALL-45.4 leaving pauses Replay and its next tap resumes', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('r79-replay-');
    final oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    Directory('${root.path}/call_audio').createSync();
    File('${root.path}/call_audio/u.wav').writeAsBytesSync(List.filled(64, 0));
    addTearDown(() {
      PathProviderPlatform.instance = oldPaths;
      root.deleteSync(recursive: true);
    });
    final methods = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.allMessagesHandler = (channel, handler, message) {
      if (channel.startsWith('xyz.luan/audioplayers')) {
        if (message != null && channel == 'xyz.luan/audioplayers') {
          final call = const StandardMethodCodec().decodeMethodCall(message);
          methods.add(call.method);
          if (call.method == 'setSourceUrl') {
            final id = (call.arguments as Map)['playerId'];
            scheduleMicrotask(
              () => tester.binding.channelBuffers.push(
                'xyz.luan/audioplayers/events/$id',
                const StandardMethodCodec().encodeSuccessEnvelope({
                  'event': 'audio.onPrepared',
                  'value': true,
                }),
                (_) {},
              ),
            );
          }
        }
        return Future.value(
          const StandardMethodCodec().encodeSuccessEnvelope(null),
        );
      }
      return handler?.call(message);
    };
    addTearDown(() => messenger.allMessagesHandler = null);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final call = _PlaybackCall();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callProvider.overrideWith(() => call),
      ],
    );
    addTearDown(c.dispose);
    c.read(callProvider);
    call.phase(CallPhase.idle);
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: visible,
              builder: (_, shown, _) => TickerMode(
                enabled: shown,
                child: Offstage(
                  offstage: !shown,
                  child: CallBubble(turn: c.read(callProvider).turns.first),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Replay'));
    await _flush(tester);
    expect(
      methods.where((m) => m == 'resume'),
      hasLength(1),
      reason: '$methods',
    );
    visible.value = false;
    await tester.pump();
    await _flush(tester);
    expect(methods, contains('pause'));
    visible.value = true;
    await tester.pump();
    await tester.tap(find.text('Replay'));
    await _flush(tester);
    expect(methods.where((m) => m == 'resume'), hasLength(2));
    await tester.pumpWidget(const SizedBox());
    await _flush(tester);
  });
}
