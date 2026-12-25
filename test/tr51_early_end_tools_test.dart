import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/llm/session_title.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

/// The owner's TR-51 A (2026-11-30): a reply the provider ends early with no
/// error, a Gemini finish reason such as OTHER, LANGUAGE or
/// MALFORMED_RESPONSE, or a stream that closes before its finish event,
/// reaches each tool as the failure it already shows: the provider's server
/// error or the network error, above the words that came. Scribe keeps its
/// earlier result (TOOLS-13 A), a session title stays the provisional name,
/// and Chat and the Workshop still end Stopped. A normal end, and a finish
/// reason Buddy doesn't know (UNC-82), stay a finished reply. Real adapters
/// and LlmService against loopback servers.

class _Speech implements SpeechService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

class _NoDictionary extends YoudaoDictionaryService {
  _NoDictionary() : super(Dio());
  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      null;
}

/// Each request gets the next of [replies], its SSE `data:` lines; the
/// connection then closes cleanly.
Future<HttpServer> _server(List<List<String>> replies) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  var n = 0;
  server.listen((r) async {
    await r.drain<void>();
    final mine = replies[n < replies.length ? n : replies.length - 1];
    n++;
    r.response.headers.set('content-type', 'text/event-stream; charset=utf-8');
    for (final line in mine) {
      r.response.write('data: $line\r\n\r\n');
    }
    await r.response.close();
  });
  addTearDown(() => server.close(force: true));
  return server;
}

/// A Gemini frame of [text], ending with [finish] when given.
String _gemini(String text, [String? finish]) => jsonEncode({
  'candidates': [
    {
      'content': {
        'role': 'model',
        'parts': [
          if (text.isNotEmpty) {'text': text},
        ],
      },
      'finishReason': ?finish,
    },
  ],
});

/// An OpenAI-compatible frame of [text], with [finish] when given.
String _compatible(String text, [String? finish]) => jsonEncode({
  'choices': [
    {
      'index': 0,
      'delta': {'content': text},
      'finish_reason': ?finish,
    },
  ],
});

/// A real [LlmService] whose one model, `p/m`, is served by [server].
Future<(LlmService, AppDatabase)> _service(
  HttpServer server, {
  bool gemini = true,
}) async {
  FlutterSecureStorage.setMockInitialValues({});
  final db = AppDatabase(NativeDatabase.memory());
  final repo = ProviderRepo(db);
  final keys = KeyringSecureKeyStore();
  await keys.write('key', 'fake');
  final APIClient adapter = gemini
      ? GoogleGenAiAdapter()
      : OpenAiAdapter(kind: ProviderKind.openAiCompatible);
  await repo.upsertProvider(
    ent.Provider(
      id: 'p',
      name: 'local',
      kind: adapter.kind,
      baseUrl: gemini
          ? 'http://127.0.0.1:${server.port}'
          : 'http://127.0.0.1:${server.port}/v1',
      keyRef: 'key',
    ),
  );
  await repo.upsertModel(
    const ent.Model(id: 'm', providerId: 'p', apiName: 'mx', displayName: 'mx'),
  );
  return (
    LlmService(
      adapters: {adapter.kind: adapter},
      providers: repo,
      keys: keys,
      attachments: AttachmentStore(db),
    ),
    db,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The real HttpClient, not flutter_test's, which answers 400 to all.
  final previous = HttpOverrides.current;
  setUp(() => HttpOverrides.global = null);
  tearDown(() => HttpOverrides.global = previous);

  Future<ProviderContainer> tools(
    List<List<String>> replies, {
    bool gemini = true,
    AppLocalizations? l10n,
  }) async {
    final server = await _server(replies);
    final (llm, db) = await _service(server, gemini: gemini);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
        llmServiceProvider.overrideWithValue(llm),
        if (l10n != null) appLocalizationsProvider.overrideWithValue(l10n),
        translateModelRefProvider.overrideWith(_Model.new),
        speechServiceProvider.overrideWithValue(_Speech()),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.checking()),
        ),
        youdaoDictionaryServiceProvider.overrideWithValue(_NoDictionary()),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    return c;
  }

  Future<TranslationEntry> translate(ProviderContainer c) async {
    final ctl = c.read(translateControllerProvider.notifier);
    await pumpEventQueue();
    ctl.setSourceText('initial', 'Hello, how are you today? Fine, thanks.');
    await ctl.translate('initial');
    await pumpEventQueue(times: 20);
    return c.read(translateControllerProvider).entries.first;
  }

  group('Translate', () {
    for (final (name, l10n) in [
      ('en', AppLocalizationsEn()),
      ('zh', AppLocalizationsZh()),
    ]) {
      for (final reason in ['OTHER', 'LANGUAGE', 'MALFORMED_RESPONSE']) {
        test('$name: Gemini $reason after words shows the server error '
            'above them', () async {
          final c = await tools([
            [_gemini('Hola, ¿cómo', reason)],
          ], l10n: l10n);
          final card = await translate(c);
          expect(card.translation, 'Hola, ¿cómo');
          expect(card.phase, TranslatePhase.error);
          expect(card.error, l10n.errorServer);
          expect(card.stopped, isFalse);
        });
      }
    }

    test('an OpenAI-compatible stream that closes early shows the network '
        'error above the words', () async {
      final c = await tools([
        [_compatible('Hola, ¿cómo')],
      ], gemini: false);
      final card = await translate(c);
      expect(card.translation, 'Hola, ¿cómo');
      expect(card.phase, TranslatePhase.error);
      expect(card.error, AppLocalizationsEn().errorNetwork);
    });

    test('Gemini LANGUAGE with no words over a translation keeps it, the '
        'server error above it', () async {
      final c = await tools([
        [_gemini('Hola, ¿cómo estás hoy?', 'STOP')],
        [_gemini('', 'LANGUAGE')],
      ]);
      final first = await translate(c);
      expect(first.phase, TranslatePhase.done);
      final again = await translate(c);
      expect(again.translation, 'Hola, ¿cómo estás hoy?');
      expect(again.phase, TranslatePhase.error);
      expect(again.error, AppLocalizationsEn().errorServer);
    });

    for (final (name, reply, gemini) in [
      ('Gemini STOP', _gemini('Hola, ¿cómo estás?', 'STOP'), true),
      (
        "a local server's own finish reason",
        _compatible('Hola, ¿cómo estás?', 'eos_token'),
        false,
      ),
    ]) {
      test('$name stays a finished translation', () async {
        final c = await tools([
          [reply],
        ], gemini: gemini);
        final card = await translate(c);
        expect(card.translation, 'Hola, ¿cómo estás?');
        expect(card.phase, TranslatePhase.done);
        expect(card.error, isNull);
      });
    }
  });

  test('Scribe: a Rewrite Gemini ends with OTHER keeps the earlier result, '
      'the server error shown', () async {
    final c = await tools([
      [_gemini('The meeting moved to Thursday at 3pm.', 'STOP')],
      [_gemini('The meeting moved to Thurs', 'OTHER')],
    ]);
    await c.read(scribeModelProvider.notifier).set('p/m');
    final ctl = c.read(scribeControllerProvider.notifier);
    await pumpEventQueue(times: 50);
    final id = c.read(scribeControllerProvider).entries.first.id;
    ctl.setInput(id, 'Meeting notes: the meeting moved to Thursday at 3pm.');
    ctl.setMode(id, ScribeMode.rewrite);
    await ctl.run(id);
    await pumpEventQueue(times: 20);
    expect(
      c.read(scribeControllerProvider).entries.first.output,
      'The meeting moved to Thursday at 3pm.',
    );
    await ctl.run(id);
    await pumpEventQueue(times: 40);
    final e = c.read(scribeControllerProvider).entries.first;
    expect(e.output, 'The meeting moved to Thursday at 3pm.');
    expect(e.phase, ScribePhase.error);
    expect(e.error, AppLocalizationsEn().errorServer);
  });

  test('Lookup: an AI answer Gemini ends with OTHER shows the server '
      'error', () async {
    final c = await tools([
      [_gemini('**Meaning:**\nA tube', 'OTHER')],
    ]);
    await c.read(dictionaryModelProvider.notifier).set('p/m');
    await c.read(dictionaryControllerProvider.notifier).lookup('kaleidoscope');
    await pumpEventQueue(times: 20);
    final s = c.read(dictionaryControllerProvider);
    expect(s.phase, DictPhase.error);
    expect(s.llmError?.kind, LlmErrorKind.server);
  });

  for (final (name, reply, gemini) in [
    ('Gemini OTHER', _gemini('Balcony Her', 'OTHER'), true),
    ('an OpenAI-compatible early close', _compatible('Balcony Her'), false),
  ]) {
    test('a session title cut by $name is not kept', () async {
      final server = await _server([
        [reply],
      ]);
      final (llm, db) = await _service(server, gemini: gemini);
      addTearDown(db.close);
      final title = await generateSessionTitle(
        llm: llm,
        modelRef: 'p/m',
        userText: 'Plants for a shady balcony?',
        assistantText: 'Ferns and hostas do well in shade.',
      );
      expect(title, isNull);
    });
  }

  test("Chat's and the Workshop's reply over Gemini OTHER still ends "
      'Stopped, with no error; a tool gets the server error first', () async {
    final server = await _server([
      [_gemini('Hola, ¿cómo', 'OTHER')],
    ]);
    final (llm, db) = await _service(server);
    addTearDown(db.close);
    const hello = [
      Message(role: Role.user, parts: [TextPart('hello')]),
    ];
    final kept = await llm
        .chat(
          const ChatTurnRequest(
            modelRef: 'p/m',
            messages: hello,
            keepsCutOffReply: true,
          ),
        )
        .toList();
    expect(kept.whereType<StreamError>(), isEmpty);
    expect(kept.whereType<StreamDone>().single.reason, FinishReason.error);

    final tool = await llm
        .chat(const ChatTurnRequest(modelRef: 'p/m', messages: hello))
        .toList();
    expect(tool[tool.length - 2], isA<StreamError>());
    expect(
      tool.whereType<StreamError>().single.error,
      isA<LlmError>()
          .having((e) => e.kind, 'kind', LlmErrorKind.server)
          .having((e) => e.providerCode, 'providerCode', 'OTHER'),
    );
  });
}
