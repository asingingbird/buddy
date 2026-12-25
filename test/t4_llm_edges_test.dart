import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/session_title.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service.dart';
import 'package:buddy/services/web/web_fetcher.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class TitleLlm extends Fake implements LlmService {
  ChatTurnRequest? request;
  LlmCancelToken? token;
  bool cancelBeforeResult = false;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    request = req;
    token = cancel;
    if (cancelBeforeResult) cancel?.cancel();
    yield const TextDelta('Title');
  }
}

class Backend implements SearchBackend {
  Backend(this.id);
  @override
  final String id;
  int runs = 0;
  @override
  String get label => id;
  @override
  bool get requiresKey => false;
  @override
  String get defaultEndpoint => 'https://example.com';
  @override
  Future<SearchResponse> search(
    SearchQuery query, {
    required String apiKey,
    String? baseUrlOverride,
    CancelToken? cancelToken,
  }) async {
    runs++;
    return const SearchResponse(results: []);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('title seed does not split a UTF-16 surrogate pair', () async {
    final llm = TitleLlm();
    await generateSessionTitle(
      llm: llm,
      modelRef: 'p/m',
      userText: '${'a' * 799}\u{1f600}tail',
      assistantText: 'answer',
    );
    final seed = llm.request!.messages[1].text;
    expect(seed.runes.any((r) => r >= 0xd800 && r <= 0xdfff), isFalse);
    expect(seed.length, lessThanOrEqualTo(800));
  });

  test(
    'title forwards owned token and discards a cancelled late result',
    () async {
      final llm = TitleLlm()..cancelBeforeResult = true;
      final token = LlmCancelToken();
      final title = await generateSessionTitle(
        llm: llm,
        modelRef: 'p/m',
        userText: 'subject',
        assistantText: 'answer',
        cancel: token,
      );
      expect(llm.token, same(token));
      expect(token.isCancelled, isTrue);
      expect(title, isNull);
    },
  );

  test('cancelled title never starts its model request', () async {
    final llm = TitleLlm();
    final title = await generateSessionTitle(
      llm: llm,
      modelRef: 'p/m',
      userText: 'subject',
      assistantText: 'answer',
      cancel: LlmCancelToken()..cancel(),
    );
    expect(llm.request, isNull);
    expect(title, isNull);
  });

  test(
    'fetch chunk boundaries preserve pairs and continuation offsets',
    () async {
      HttpOverrides.global = null;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      const text = 'ab\u{1f600}cd';
      server.listen((req) async {
        req.response.headers.contentType = ContentType.text;
        req.response.write(text);
        await req.response.close();
      });
      final fetcher = WebFetcher(
        resolve: (_) async => [InternetAddress('93.184.216.34')],
        connect: (address, port, host) {
          if (port == 443) throw const SocketException('no TLS');
          return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
        },
      );
      final first =
          await fetcher.fetch('http://example.test', chunkChars: 3) as WebPage;
      final next =
          await fetcher.fetch(
                'http://example.test',
                offset: first.end,
                chunkChars: 3,
              )
              as WebPage;
      final last =
          await fetcher.fetch(
                'http://example.test',
                offset: next.end,
                chunkChars: 3,
              )
              as WebPage;
      expect(first.markdown, 'ab');
      expect(next.offset, first.end);
      expect(first.markdown + next.markdown + last.markdown, text);
      final midPair =
          await fetcher.fetch('http://example.test', offset: 3, chunkChars: 3)
              as WebPage;
      expect(midPair.offset, 2);
      expect(
        midPair.markdown.runes.any((r) => r >= 0xd800 && r <= 0xdfff),
        isFalse,
      );
      final tiny =
          await fetcher.fetch('http://example.test', offset: 2, chunkChars: 1)
              as WebPage;
      expect(tiny.markdown, '\u{1f600}');
    },
  );

  for (final fallback in [false, true]) {
    test(
      'invalid legacy search override ${fallback ? 'continues fallback' : 'returns error outcome'}',
      () async {
        FlutterSecureStorage.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final settings = SettingsRepo(db);
        final config = SearchConfigRepo(settings, KeyringSecureKeyStore());
        await config.setEngineOrder(['tavily', 'brave']);
        await settings.setString(
          'search.tavily.baseUrl',
          'http://192.168.1.1/search',
        );
        await config.setOverrideEnabled('tavily', true);
        // With its key: a key-less engine may use plain HTTP on the local
        // network (owner, 2026-11-29, LAN-HTTP C).
        await config.addKey('tavily', 'tvly-key');
        final bad = Backend('tavily');
        final good = Backend('brave');
        final search = SearchService(
          config: config,
          backends: {'tavily': bad, if (fallback) 'brave': good},
        );
        final outcome = await search.run('query');
        expect(outcome.ok, fallback);
        expect(bad.runs, 0);
        if (fallback) expect(good.runs, 1);
        if (!fallback) expect(outcome.text, contains('Web search failed:'));
      },
    );
  }
}
