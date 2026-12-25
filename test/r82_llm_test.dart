import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/llm/session_title.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/web/web_fetcher.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/drop_server.dart';

final _routes = <(String, APIClient Function(), String, String)>[
  (
    'Claude',
    AnthropicAdapter.new,
    'claude-x',
    'event: content_block_delta\ndata: {"index":0,"delta":{"type":"text_delta","text":"Hello there"}}\n\n',
  ),
  (
    'Gemini',
    GoogleGenAiAdapter.new,
    'gemini-x',
    'data: {"candidates":[{"content":{"parts":[{"text":"Hello there"}]}}]}\n\n',
  ),
  (
    'Compatible',
    () => OpenAiAdapter(kind: ProviderKind.openAiCompatible),
    'model-x',
    'data: {"choices":[{"index":0,"delta":{"content":"Hello there"}}]}\n\n',
  ),
  (
    'Responses',
    OpenAiAdapter.new,
    'gpt-6',
    'data: {"type":"response.output_text.delta","item_id":"m1","content_index":0,"delta":"Hello there"}\n\n',
  ),
];

/// A `web_fetch` the tool loop offers; never called here.
class _Fetch implements BuddyTool {
  @override
  String get name => 'web_fetch';
  @override
  ToolNetwork get network => ToolNetwork.openWeb;
  @override
  ToolSpec spec(ToolContext ctx) => const ToolSpec(
    name: 'web_fetch',
    description: 'Reads a web page.',
    parameters: {
      'type': 'object',
      'properties': {
        'url': {'type': 'string'},
      },
    },
  );
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async =>
      const ToolResult('page text', summary: 'Page');
}

/// A real [LlmService] on [adapter], its one model at [baseUrl]; with
/// [tools], a model that takes tools and a `web_fetch` to offer it.
Future<(LlmService, AppDatabase)> _service(
  APIClient adapter,
  String model,
  String baseUrl, {
  bool tools = false,
}) async {
  FlutterSecureStorage.setMockInitialValues({});
  final db = AppDatabase(NativeDatabase.memory());
  final repo = ProviderRepo(db);
  final keys = KeyringSecureKeyStore();
  await keys.write('key', 'fake');
  await repo.upsertProvider(
    ent.Provider(
      id: 'p',
      name: 'local',
      kind: adapter.kind,
      baseUrl: baseUrl,
      keyRef: 'key',
    ),
  );
  await repo.upsertModel(
    ent.Model(
      id: 'm',
      providerId: 'p',
      apiName: model,
      displayName: model,
      caps: ent.ModelCapabilities(tools: tools),
    ),
  );
  return (
    LlmService(
      adapters: {adapter.kind: adapter},
      providers: repo,
      keys: keys,
      attachments: AttachmentStore(db),
      webFetch: tools ? _Fetch() : null,
    ),
    db,
  );
}

/// A plain http server on loopback serving [text] as a page.
Future<HttpServer> _httpPage(String text) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    req.response.headers.set('content-type', 'text/html; charset=utf-8');
    req.response.write('<html><body><p>$text</p></body></html>');
    await req.response.close();
  });
  return server;
}

/// A loopback server that takes connections and never says a word.
Future<ServerSocket> _silent() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final held = <Socket>[];
  server.listen(held.add);
  addTearDown(() async {
    for (final socket in held) {
      socket.destroy();
    }
    await server.close();
  });
  return server;
}

/// A connection the far end never answers: its packets are dropped. Like a
/// real one, it fails when cancelled, and tells [onCancel].
Future<ConnectionTask<Socket>> _dropped({void Function()? onCancel}) async {
  final socket = Completer<Socket>();
  return ConnectionTask.fromSocket(socket.future, () {
    onCancel?.call();
    if (!socket.isCompleted) {
      socket.completeError(const SocketException('Connection cancelled'));
    }
  });
}

const _hello = [
  Message(role: Role.user, parts: [TextPart('hello')]),
];

void main() {
  group('REG-296: a connection cut off mid-answer is the error it was before '
      'round 80, except where a reply keeps it (Chat, the Workshop)', () {
    for (final (name, adapter, model, frame) in _routes) {
      for (final mode in ['chunked', 'length']) {
        test(
          '$name $mode: thrown for a tool, a Stopped end for a reply',
          () async {
            final server = await dropServer(frame, mode);
            addTearDown(server.close);
            final (llm, db) = await _service(
              adapter(),
              model,
              'http://127.0.0.1:${server.port}',
            );
            addTearDown(db.close);
            // A tool, a title or Call: the text, then the connection's error.
            final seen = <LlmStreamEvent>[];
            Object? thrown;
            try {
              await for (final e in llm.chat(
                const ChatTurnRequest(modelRef: 'p/m', messages: _hello),
              )) {
                seen.add(e);
              }
            } catch (error) {
              thrown = error;
            }
            expect(thrown, isA<HttpException>());
            expect(
              seen.whereType<TextDelta>().map((e) => e.text).join(),
              'Hello there',
            );
            expect(seen.whereType<StreamDone>(), isEmpty);
            // Chat's and the Workshop's reply: Stopped, nothing thrown.
            final kept = await llm
                .chat(
                  const ChatTurnRequest(
                    modelRef: 'p/m',
                    messages: _hello,
                    keepsCutOffReply: true,
                  ),
                )
                .toList();
            expect(kept.whereType<StreamError>(), isEmpty);
            expect(
              kept.whereType<StreamDone>().single.reason,
              FinishReason.error,
            );
          },
        );
      }
      // A clean early end (the stream closes with no finish event) is the
      // network error on every route, as GPT-6's was before round 80 (owner,
      // 2026-11-30, TR-51 A; it was done on the other routes).
      test('$name clean early end: the network error for a tool, a Stopped end '
          'for a reply', () async {
        final server = await dropServer(frame, 'clean');
        addTearDown(server.close);
        final (llm, db) = await _service(
          adapter(),
          model,
          'http://127.0.0.1:${server.port}',
          tools: true,
        );
        addTearDown(db.close);
        for (final tools in [false, true]) {
          final events = await llm
              .chat(
                ChatTurnRequest(
                  modelRef: 'p/m',
                  messages: _hello,
                  webFetch: tools,
                ),
              )
              .toList();
          expect(
            events.whereType<TextDelta>().map((e) => e.text).join(),
            'Hello there',
          );
          expect(
            events.last,
            isA<StreamDone>().having(
              (e) => e.reason,
              'reason',
              FinishReason.error,
            ),
          );
          expect(
            [for (final e in events.whereType<StreamError>()) e.error.kind],
            [LlmErrorKind.network],
            reason: 'tools: $tools',
          );
          expect(events[events.length - 2], isA<StreamError>());
          if (name == 'Responses') {
            expect(
              events.whereType<StreamError>().single.error.message,
              'Responses stream ended before a terminal response event.',
            );
          }
          // Chat's and the Workshop's reply: Stopped, no error.
          final kept = await llm
              .chat(
                ChatTurnRequest(
                  modelRef: 'p/m',
                  messages: _hello,
                  webFetch: tools,
                  keepsCutOffReply: true,
                ),
              )
              .toList();
          expect(kept.whereType<StreamError>(), isEmpty);
          expect(
            kept.whereType<StreamDone>().single.reason,
            FinishReason.error,
          );
        }
      });
    }

    test('a generated title cut off mid-answer is not kept', () async {
      final (name, adapter, model, frame) = _routes[2];
      expect(name, 'Compatible');
      final server = await dropServer(
        frame.replaceFirst('Hello there', 'Balcony Her'),
        'chunked',
      );
      addTearDown(server.close);
      final (llm, db) = await _service(
        adapter(),
        model,
        'http://127.0.0.1:${server.port}',
      );
      addTearDown(db.close);
      final title = await generateSessionTitle(
        llm: llm,
        modelRef: 'p/m',
        userText: 'Plants for a shady balcony?',
        assistantText: 'Ferns and hostas do well in shade.',
      );
      expect(title, isNull);
    });
  });

  group('REG-296: the Workshop helper\'s reply cut off mid-answer ends '
      'Stopped, as Chat\'s', () {
    for (final (route, mode) in [
      ('Compatible', 'chunked'),
      ('Compatible', 'length'),
      ('Responses', 'clean'),
    ]) {
      test('$route $mode', () async {
        final (_, adapter, model, frame) = _routes.firstWhere(
          (r) => r.$1 == route,
        );
        final server = await dropServer(frame, mode);
        addTearDown(server.close);
        final (llm, db) = await _service(
          adapter(),
          model,
          'http://127.0.0.1:${server.port}',
          tools: true,
        );
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
            llmServiceProvider.overrideWithValue(llm),
          ],
        );
        addTearDown(() async {
          await pumpEventQueue();
          container.dispose();
          await db.close();
        });
        await container.read(providersControllerProvider.future);
        final keep = container.listen(workshopControllerProvider, (_, _) {});
        addTearDown(keep.close);
        final workshop = container.read(workshopControllerProvider.notifier)
          ..start()
          ..setModel('p/m');
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await workshop.send('Build me a tutor');
        final end = DateTime.now().add(const Duration(seconds: 10));
        while (container.read(workshopControllerProvider).sending) {
          if (DateTime.now().isAfter(end)) fail('the reply never ended');
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final reply = container
            .read(workshopControllerProvider)
            .messages
            .lastWhere((m) => m.role == Role.assistant);
        expect(reply.text, 'Hello there');
        expect(reply.incomplete, isTrue);
        expect(reply.error, isNull);
      });
    }
  });

  group('LLM-40: page conversion', () {
    late HttpServer server;
    late WebFetcher fetcher;
    final pages = <String, String>{};

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final res = req.response;
        res.headers.set('content-type', 'text/html; charset=utf-8');
        res.add(utf8.encode(pages[req.uri.path]!));
        await res.close();
      });
      fetcher = WebFetcher(
        resolve: (_) async => [InternetAddress('93.184.216.34')],
        connect: (_, port, _) {
          if (port == 443) throw const SocketException('no https here');
          return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
        },
      );
    });

    tearDown(() async => server.close(force: true));

    Future<String> read(String body) async {
      final path = '/p${pages.length}';
      pages[path] = '<html><body>$body</body></html>';
      final page = await fetcher.fetch('http://example.test$path') as WebPage;
      return page.markdown;
    }

    test(
      'line 1: a hidden article does not replace the shown content',
      () async {
        final long = List.filled(40, 'Hidden words of an old view.').join(' ');
        final markdown = await read(
          '<div><h1>Visible doc</h1><p>The page you see.</p></div>'
          '<div hidden><article><p>$long</p></article></div>',
        );
        expect(markdown, contains('# Visible doc'));
        expect(markdown, contains('The page you see.'));
        // until-found is shown on a search, so it still counts.
        final shown = await read(
          '<div><p>Intro.</p></div>'
          '<div hidden="until-found"><article><p>$long</p></article></div>',
        );
        expect(shown, isNot(contains('Intro.')));
        expect(shown, contains('Hidden words of an old view.'));
      },
    );

    test('line 2: a <br> in code inside a cell, a heading or bold keeps the '
        'words apart', () async {
      expect(
        await read(
          '<table><tr><th>Call</th></tr>'
          '<tr><td><code>int f(a,<br>b)</code></td></tr></table>',
        ),
        '| Call |\n| --- |\n| `int f(a, b)` |',
      );
      expect(await read('<h3><code>foo<br>bar</code></h3>'), '### `foo bar`');
      expect(
        await read('<p><strong><code>one<br>two</code></strong></p>'),
        '**`one two`**',
      );
    });

    test(
      'line 2: a <br> at either end of the code adds nothing, as before',
      () async {
        expect(await read('<h3><code>foo<br></code></h3>'), '### `foo`');
        expect(
          await read(
            '<table><tr><th>A</th></tr>'
            '<tr><td><code><br>bar</code></td></tr></table>',
          ),
          '| A |\n| --- |\n| `bar` |',
        );
        // Spaces of its own at its ends stay as they were.
        expect(await read('<h3><code> foo<br></code></h3>'), '### ` foo`');
      },
    );

    test('line 3: a ruby reading sits in brackets after its base', () async {
      expect(
        await read('<p><ruby>漢<rt>かん</rt>字<rt>じ</rt></ruby></p>'),
        '漢(かん)字(じ)',
      );
      // With <rp>, the page's own brackets, once.
      expect(
        await read('<p><ruby>漢<rp>(</rp><rt>かん</rt><rp>)</rp></ruby></p>'),
        '漢(かん)',
      );
      expect(
        await read('<h2><ruby>東京<rt>とうきょう</rt></ruby></h2>'),
        '## 東京(とうきょう)',
      );
    });

    test(
      'line 3: a ruby in a link too; an empty reading adds no brackets',
      () async {
        // An in-page link (NHK News Web Easy's dictionary links) reads as its
        // text alone.
        expect(
          await read(
            '<p><a href="#"><ruby>漢字<rt>かんじ</rt></ruby></a>を'
            '<ruby>読<rt>よ</rt></ruby>む</p>',
          ),
          '漢字(かんじ)を読(よ)む',
        );
        expect(
          await read('<h2><a href="/w"><ruby>東京<rt>とうきょう</rt></ruby></a></h2>'),
          '## [東京(とうきょう)](http://example.test/w)',
        );
        expect(
          await read('<p><ruby>漢<rt>かん</rt>の<rt></rt></ruby></p>'),
          '漢(かん)の',
        );
        expect(
          await read('<h2><ruby>漢<rt>かん</rt>の<rt> </rt></ruby></h2>'),
          '## 漢(かん)の',
        );
        expect(
          await read('<p><a href="/k"><ruby>漢<rt></rt></ruby></a></p>'),
          '[漢](http://example.test/k)',
        );
      },
    );
  });

  group('LLM-47 line 1: an http address whose https connection does not '
      'come', () {
    WebFetcher fetcher(
      Duration timeout,
      FutureOr<ConnectionTask<Socket>> Function(int port) connect,
    ) => WebFetcher(
      timeout: timeout,
      resolve: (_) async => [InternetAddress('93.184.216.34')],
      connect: (_, port, _) async => connect(port),
    );

    Matcher failure(WebFetchFailure kind, [String? message]) =>
        isA<WebFetchException>()
            .having((e) => e.kind, 'kind', kind)
            .having((e) => e.message, 'message', message ?? anything);

    test(
      'an http-only site whose port 443 drops packets is read over http',
      () async {
        final page = await _httpPage('Plain http page');
        addTearDown(() => page.close(force: true));
        final clock = Stopwatch()..start();
        final read =
            await fetcher(
                  const Duration(seconds: 9),
                  (port) => port == 443
                      ? _dropped()
                      : Socket.startConnect(
                          InternetAddress.loopbackIPv4,
                          page.port,
                        ),
                ).fetch('http://example.test/')
                as WebPage;
        expect(read.markdown, contains('Plain http page'));
        expect(read.url, 'http://example.test/');
        expect(clock.elapsed, lessThan(const Duration(seconds: 8)));
      },
    );

    test('the https attempt that loses is torn down as http\'s page comes: '
        'its connection cancelled, no timer left running', () async {
      final page = await _httpPage('Plain http page');
      addTearDown(() => page.close(force: true));
      final cancelled = <int>[];
      final timers = <Timer>[];
      final read =
          await runZoned(
                () => fetcher(
                  const Duration(seconds: 9),
                  (port) => port == 443
                      ? _dropped(onCancel: () => cancelled.add(443))
                      : Socket.startConnect(
                          InternetAddress.loopbackIPv4,
                          page.port,
                        ),
                ).fetch('http://example.test/'),
                zoneSpecification: ZoneSpecification(
                  createTimer: (self, parent, zone, duration, f) {
                    final timer = parent.createTimer(zone, duration, f);
                    timers.add(timer);
                    return timer;
                  },
                ),
              )
              as WebPage;
      expect(read.markdown, contains('Plain http page'));
      await pumpEventQueue();
      // Now, not at the 9 s deadline.
      expect(cancelled, [443]);
      expect(timers.where((t) => t.isActive), isEmpty);
    });

    test('a 443 that takes the connection but never answers TLS: read over '
        'http', () async {
      final page = await _httpPage('Plain http page');
      addTearDown(() => page.close(force: true));
      final silent = await _silent();
      final clock = Stopwatch()..start();
      final read =
          await fetcher(
                const Duration(seconds: 9),
                (port) => Socket.startConnect(
                  InternetAddress.loopbackIPv4,
                  port == 443 ? silent.port : page.port,
                ),
              ).fetch('http://example.test/')
              as WebPage;
      expect(read.markdown, contains('Plain http page'));
      expect(clock.elapsed, lessThan(const Duration(seconds: 8)));
    });

    test('an https connection that comes after 5 s is still waited for when '
        'http is refused: its own answer, not "Could not connect"', () async {
      // The far end of 443 takes the connection at 6 s and answers the TLS
      // hello in plain text: the fetch reports that (as at 24ce017c), not
      // the refused http at 5 s. (A test can't trust a certificate of its
      // own, so no https page is read here.)
      final plain = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(plain.close);
      plain.listen(
        (socket) => socket.listen(
          (_) => socket.add(utf8.encode('HTTP/1.1 400 Bad Request\r\n\r\n')),
          onError: (Object _) {},
        ),
      );
      final clock = Stopwatch()..start();
      await expectLater(
        fetcher(const Duration(seconds: 9), (port) async {
          if (port != 443) throw const SocketException('Connection refused');
          return ConnectionTask.fromSocket(
            Future<Socket>.delayed(
              const Duration(seconds: 6),
              () => Socket.connect(InternetAddress.loopbackIPv4, plain.port),
            ),
            () {},
          );
        }).fetch('http://example.test/'),
        throwsA(failure(WebFetchFailure.certificate)),
      );
      expect(clock.elapsed, greaterThan(const Duration(milliseconds: 5900)));
      expect(clock.elapsed, lessThan(const Duration(seconds: 8)));
    });

    test('no answer on either port: the fetch fails at its deadline', () async {
      final clock = Stopwatch()..start();
      await expectLater(
        fetcher(
          const Duration(seconds: 6),
          (_) => _dropped(),
        ).fetch('http://example.test/'),
        throwsA(
          failure(
            WebFetchFailure.limit,
            'The site did not answer in 6 seconds.',
          ),
        ),
      );
      expect(clock.elapsed, greaterThan(const Duration(milliseconds: 5900)));
      expect(clock.elapsed, lessThan(const Duration(seconds: 8)));
    });

    test('Stop while both are tried ends the fetch at once', () async {
      final cancel = WebFetchCancel();
      Timer(const Duration(milliseconds: 5500), cancel.cancel);
      final clock = Stopwatch()..start();
      await expectLater(
        fetcher(
          const Duration(seconds: 9),
          (_) => _dropped(),
        ).fetch('http://example.test/', cancel: cancel),
        throwsA(failure(WebFetchFailure.cancelled)),
      );
      expect(clock.elapsed, lessThan(const Duration(milliseconds: 6500)));
    });

    test('an https address keeps its whole deadline and is never tried over '
        'http', () async {
      final ports = <int>[];
      final clock = Stopwatch()..start();
      await expectLater(
        fetcher(const Duration(seconds: 6), (port) {
          ports.add(port);
          return _dropped();
        }).fetch('https://example.test/'),
        throwsA(
          failure(
            WebFetchFailure.limit,
            'The site did not answer in 6 seconds.',
          ),
        ),
      );
      expect(clock.elapsed, greaterThan(const Duration(milliseconds: 5900)));
      expect(ports, [443]);
    });
  });

  group('LLM-47 line 2: Kimi\'s out-of-balance 429 is the quota message, '
      'with no retry', () {
    for (final message in [
      'Account balance is insufficient or the account has been disabled',
      'Token quota is insufficient',
    ]) {
      for (final anthropic in [false, true]) {
        test('${anthropic ? 'Anthropic-shaped' : 'OpenAI-compatible'}: '
            '$message', () async {
          var requests = 0;
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => server.close(force: true));
          server.listen((req) async {
            requests++;
            await req.drain<void>();
            req.response
              ..statusCode = 429
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode(
                  anthropic
                      ? {
                          'type': 'error',
                          'error': {
                            'type': 'exceeded_current_quota_error',
                            'message': message,
                          },
                        }
                      : {
                          'error': {
                            'message': message,
                            'type': 'exceeded_current_quota_error',
                          },
                        },
                ),
              );
            await req.response.close();
          });
          final (llm, db) = await _service(
            anthropic
                ? AnthropicAdapter()
                : OpenAiAdapter(kind: ProviderKind.openAiCompatible),
            'kimi-k3.1-pro',
            'http://127.0.0.1:${server.port}',
          );
          addTearDown(db.close);
          final events = await llm
              .chat(const ChatTurnRequest(modelRef: 'p/m', messages: _hello))
              .toList();
          expect(events.whereType<StreamRetrying>(), isEmpty);
          expect(
            events.whereType<StreamError>().single.error.kind,
            LlmErrorKind.quotaExceeded,
          );
          expect(requests, 1);
        });
      }
    }
  });

  group('LLM-46 line 1: the guides\' generation-only FLUX families in every '
      'host\'s spelling are not guessed able to edit', () {
    for (final name in [
      'black-forest-labs/FLUX.1-schnell',
      'black-forest-labs/FLUX.1-schnell-Free',
      'black-forest-labs/flux-schnell',
      'fal-ai/flux/schnell',
      'flux-1-schnell',
      'black-forest-labs/FLUX.1.1-pro',
      'black-forest-labs/flux-1.1-pro',
      'black-forest-labs/flux-1.1-pro-ultra',
      'fal-ai/flux-pro/v1.1',
      'flux-pro-1.1',
    ]) {
      test(name, () {
        final caps = ent.ModelCapabilities.infer(name);
        expect(caps.imageGen, isTrue);
        expect(caps.imageEdit, isFalse);
        final saved = caps.copyWith(imageEdit: true).stampProvenance({
          'imageEdit': CapabilitySource.inferred,
        });
        expect(saved.refreshCapabilityInference(name).imageEdit, isFalse);
      });
    }
    for (final name in [
      'black-forest-labs/FLUX.1-kontext-pro',
      'flux-kontext-max',
      'black-forest-labs/FLUX.1-dev',
      'black-forest-labs/FLUX.1-pro',
      'gpt-image-1',
    ]) {
      test('$name keeps its editing guess', () {
        expect(ent.ModelCapabilities.infer(name).imageEdit, isTrue);
      });
    }
  });

  group('LLM-47 line 3: no edits route means no editing', () {
    const creds = ProviderCredentials(apiKey: 'k', baseUrl: 'https://x');
    Dio answering(int status, String body, {String type = 'application/json'}) {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) => handler.reject(
            DioException(
              requestOptions: options,
              response: Response<dynamic>(
                requestOptions: options,
                statusCode: status,
                data: body,
                headers: Headers.fromMap({
                  'content-type': [type],
                }),
              ),
              type: DioExceptionType.badResponse,
            ),
            true,
          ),
        ),
      );
      return dio;
    }

    for (final (status, body, type) in [
      (
        404,
        '<html><head><title>404 Not Found</title></head><body><center>'
            '<h1>404 Not Found</h1></center><hr><center>nginx</center>'
            '</body></html>',
        'text/html',
      ),
      (404, '{"error":{"message":"Not Found"}}', 'application/json'),
      (405, '{"detail":"Method Not Allowed"}', 'application/json'),
      (
        415,
        '{"code":"Client specified an invalid argument",'
            '"error":"Expected Content-Type application/json"}',
        'application/json',
      ),
    ]) {
      test('$status ${type.split('/').last}', () async {
        final a = OpenAiAdapter(
          kind: ProviderKind.openAiCompatible,
          dio: answering(status, body, type: type),
        );
        expect(
          await a.probeImageEdit(
            creds,
            'black-forest-labs/FLUX.1-schnell',
            imageGen: true,
          ),
          isFalse,
        );
      });
    }

    // The owner's part (LLM-47.3's card): an unclear answer still takes the
    // generation verdict.
    test('400 and 422 still derive from the generation verdict', () async {
      for (final (status, body) in [
        (400, '{"error":{"message":"Invalid \'prompt\': empty string."}}'),
        (422, '{"detail":[{"msg":"field required"}]}'),
      ]) {
        final a = OpenAiAdapter(
          kind: ProviderKind.openAiCompatible,
          dio: answering(status, body),
        );
        expect(
          await a.probeImageEdit(creds, 'some-image-model', imageGen: true),
          isTrue,
        );
      }
    });
  });
}
