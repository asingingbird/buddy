// Probe (eighteenth review, callers): round 78's StopFocusHandoff `_waiting`
// change (4ff09b8e, TOOLS-42 line 3) in the composer's microphone slot. While
// dictating, the slot holds only the wave (no control), so the focus falls
// back to the message box. Where is it once dictation ends, and what does the
// next Enter do?
import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Speech implements SpeechService {
  final events = StreamController<SttEvent>.broadcast();
  var sessions = 0;
  var stops = 0;

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('test');

  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    sessions++;
    return SpeechInputSession(
      events: events.stream,
      stop: () async {
        stops++;
      },
      cancel: cancelListening,
      pause: () async {},
      resume: () async {},
      onSetLanguage: (_) async {},
    );
  }

  @override
  Future<void> cancelListening() async {}

  @override
  Future<List<SttLocale>> sttLocales() async => const [
    SttLocale(''),
    SttLocale('en'),
    SttLocale('zh'),
  ];

  @override
  Future<String?> sttLocalePref() async => null;

  @override
  Future<void> warmUp() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
  @override
  String get currentSessionId => 'fixture';
  final sent = <String>[];
  @override
  Future<void> send(
    String text, {
    List<String> imageFileIds = const [],
    List<DocAttachment> docFiles = const [],
  }) async {
    sent.add(text);
  }
}

String _describe(FocusNode? node) {
  final ctx = node?.context;
  if (ctx == null) return '$node';
  String? tip;
  var field = ctx.widget is EditableText;
  ctx.visitAncestorElements((e) {
    final w = e.widget;
    if (w is EditableText) field = true;
    if (tip == null && w is Tooltip) tip = w.message;
    if (tip == null && w is IconButton) tip = w.tooltip;
    return tip == null;
  });
  return field ? 'the message box' : (tip ?? ctx.widget.runtimeType.toString());
}

String _focus() => _describe(FocusManager.instance.primaryFocus);

Future<(ProviderContainer, _Chat, _Speech)> _setUp(WidgetTester tester) async {
  late AppDatabase db;
  late _Chat chat;
  late ProviderContainer container;
  final speech = _Speech();
  await tester.runAsync(() async {
    db = AppDatabase(NativeDatabase.memory());
    chat = _Chat();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        chatControllerProvider.overrideWith(() => chat),
        speechServiceProvider.overrideWithValue(speech),
      ],
    );
    final providers = ProviderRepo(db);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'Test',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.test',
        keyRef: 'key',
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'test',
        displayName: 'Test model',
        caps: ent.ModelCapabilities(),
      ),
    );
    await container.read(providersControllerProvider.future);
    container.read(chatControllerProvider.notifier);
  });
  addTearDown(() async {
    container.dispose();
    await tester.runAsync(db.close);
    await speech.events.close();
  });
  tester.view.physicalSize = const Size(900, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(l10nProviderHost(container, const ChatScreen()));
  await tester.pumpAndSettle();
  return (container, chat, speech);
}

Future<void> _pumps(WidgetTester tester, [int n = 4]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  testWidgets(
    'REG-285: desktop keyboard mic, typing in the box while dictating, '
    'recognizer ends by itself',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        final (_, chat, speech) = await _setUp(tester);
        final box = find.byType(EditableText).last;
        String text() => (tester.widget(box) as EditableText).controller.text;
        await tester.tap(box);
        await tester.pump();
        await tester.enterText(box, 'Hello');
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        // ignore: avoid_print
        print('MT: focus=${_focus()}');
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await _pumps(tester);
        speech.events.add(const SttStateChanged(SttListenState.listening));
        await _pumps(tester);
        speech.events.add(const SttPartial('dictated words'));
        await tester.pump(const Duration(seconds: 1));
        await _pumps(tester);
        // The user fixes a word in the box while still dictating.
        await tester.enterText(box, 'Hello dictated word');
        await _pumps(tester);
        // ignore: avoid_print
        print('MT: typing while dictating, text="${text()}" focus=${_focus()}');
        speech.events.add(const SttStateChanged(SttListenState.done));
        await _pumps(tester, 6);
        // ignore: avoid_print
        print('MT: dictation ended, text="${text()}" focus=${_focus()}');
        expect(_focus(), 'the message box');
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await _pumps(tester, 6);
        // ignore: avoid_print
        print(
          'MT: after Enter: sent=${chat.sent} sessions=${speech.sessions} '
          'text="${text()}" focus=${_focus()}',
        );
        expect(chat.sent, ['Hello dictated word']);
        expect(speech.sessions, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
