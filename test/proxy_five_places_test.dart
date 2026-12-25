// Five places that blamed the server, the service, the page or a time-out
// when the user's proxy failed now name the proxy, as the rest of Buddy
// does (owner, 2026-11-27, SET-51.7 A): MCP servers, a web-search key's
// recheck, Scribe's Summarize of a link and Deepgram dictation (Lookup's and
// Saved words' recordings: test/pronunciation_clip_failure_test.dart). What
// the model reads keeps the proxy's address out (DATA-61). Only local fakes
// are contacted (test/proxy_fakes.dart).
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/mcp/mcp_client.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/network/network_proxy.dart';
import 'package:buddy/services/network/proxy_settings.dart';
import 'package:buddy/services/network/proxy_tunnel.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/search/engine_health_provider.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/web/web_fetcher.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'proxy_fakes.dart';

class _NoLlm implements LlmService {
  int requests = 0;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) {
    requests++;
    return const Stream.empty();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = lookupAppLocalizations(const Locale('en'));
  final zh = lookupAppLocalizations(const Locale('zh'));

  late NetworkProxy proxy;
  late int port;
  final direct = <String>[];
  String unreachable(AppLocalizations l10n) =>
      l10n.proxyErrorRemedy(l10n.proxyProblemUnreachable('127.0.0.1:$port'));

  setUp(() async {
    direct.clear();
    proxy = NetworkProxy(
      directOpener: (host, p) {
        direct.add(formatHostPort(host, p));
        return Socket.startConnect(host, p);
      },
    );
    HttpOverrides.global = BuddyHttpOverrides(proxy);
    port = await closedPort();
    proxy.apply(ProxySettings(enabled: true, host: '127.0.0.1', port: port));
  });
  tearDown(() {
    HttpOverrides.global = null;
    proxy.closeOpenConnections();
  });

  test('MCP servers: a server the proxy can\'t reach names the proxy, now '
      'and from the code its row keeps', () async {
    final client = McpClient('https://mcp.example.test/mcp');
    addTearDown(client.close);
    final error = await client.listTools().then<Object?>(
      (_) => null,
      onError: (Object e) => e,
    );
    expect(error, isA<McpNetworkException>());
    // The model's words stay Buddy's, without the address.
    expect((error! as McpException).message, 'Could not reach the server.');
    expect(mcpErrorText(en, error), unreachable(en));
    expect(mcpErrorText(zh, error), unreachable(zh));
    final code = mcpErrorCode(error);
    expect(mcpErrorText(en, mcpErrorFromCode(code)), unreachable(en));
    // Any other network failure keeps its words.
    expect(
      mcpErrorText(en, const McpNetworkException('')),
      en.mcpSettingsErrorNetwork,
    );
    expect(direct, isEmpty);
  });

  // SET-54 line 9: dio files a proxy failure whose words hold "timed out"
  // (Buddy words SOCKS5 reply 6 "SOCKS: timed out reaching it") as a
  // connection time-out, and MCP read that as the server's time-out.
  test('MCP servers: a SOCKS5 proxy\'s reply 6 names the proxy, not the '
      'server\'s time-out', () async {
    final socks = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(socks.close);
    socks.listen((client) {
      var stage = 0;
      final buffer = <int>[];
      client.listen((data) {
        buffer.addAll(data);
        if (stage == 0 && buffer.length >= 2 + buffer[1]) {
          buffer.removeRange(0, 2 + buffer[1]);
          client.add(const [5, 0]);
          stage = 1;
        }
        if (stage == 1 && buffer.length >= 5) {
          client.add(const [5, 6, 0, 1, 0, 0, 0, 0, 0, 0]);
          stage = 2;
          client.close().ignore();
        }
      }, onError: (Object _) {});
    });
    proxy.apply(
      ProxySettings(
        enabled: true,
        kind: ProxyKind.socks5,
        host: '127.0.0.1',
        port: socks.port,
      ),
    );
    final client = McpClient('https://mcp.example.test/mcp');
    addTearDown(client.close);
    final error = await client.listTools().then<Object?>(
      (_) => null,
      onError: (Object e) => e,
    );
    expect(error, isA<McpNetworkException>());
    expect(
      (error! as McpNetworkException).proxy?.kind,
      ProxyFailureKind.refused,
    );
    expect((error as McpException).message, 'Could not reach the server.');
    final refused = en.proxyErrorRemedy(
      en.proxyProblemRefused('127.0.0.1:${socks.port}'),
    );
    expect(mcpErrorText(en, error), refused);
    expect(mcpErrorText(en, mcpErrorFromCode(mcpErrorCode(error))), refused);
    expect(direct, isEmpty);
  });

  test('Web access: a key\'s recheck through a proxy that can\'t be reached '
      'names the proxy', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appLocalizationsProvider.overrideWithValue(en),
        searchConfigRepoProvider.overrideWithValue(
          SearchConfigRepo(SettingsRepo(db), KeyringSecureKeyStore()),
        ),
        searchBackendsProvider.overrideWithValue({'exa': ExaSearchBackend()}),
      ],
    );
    addTearDown(container.dispose);
    await container
        .read(engineHealthProvider.notifier)
        .probeKey('exa', 'secret');
    final notice = container.read(notificationServiceProvider).single;
    expect(notice.message, en.searchEngineNotice('Exa', unreachable(en)));
    expect(notice.summary, en.searchEngineNotice('Exa', en.proxyErrorShort));
    expect(direct, isEmpty);
  });

  test('Scribe: Summarize of a link the proxy can\'t fetch names the proxy, '
      'and the page reader\'s own words stay without its address', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final llm = _NoLlm();
    final fetcher = WebFetcher(proxy: proxy);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
        webFetcherProvider.overrideWithValue(fetcher),
        appLocalizationsProvider.overrideWithValue(en),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    final failure = await fetcher
        .fetchPage('https://page.example.test/')
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect(
      failure,
      isA<WebFetchException>()
          .having(
            (e) => e.message,
            'message',
            "Can't reach the network's proxy.",
          )
          .having((e) => e.proxy?.proxy, 'proxy', '127.0.0.1:$port'),
    );
    final ctl = c.read(scribeControllerProvider.notifier);
    await pumpEventQueue();
    await c.read(scribeModelProvider.notifier).set('p/m');
    final id = c.read(scribeControllerProvider).entries.single.id;
    ctl.setInput(id, 'https://page.example.test/');
    await ctl.run(id);
    await pumpEventQueue();
    final entry = c.read(scribeControllerProvider).entries.single;
    expect(entry.phase, ScribePhase.error);
    expect(entry.error, unreachable(en));
    expect(llm.requests, 0);
    expect(direct, isEmpty);
  });

  test('Deepgram: a proxy that takes the connection and never answers fails '
      'naming the proxy within the socket\'s 10 s', () async {
    // Accepts and reads, never answers: a dropped VPN, a sleeping laptop.
    final quiet = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final held = <Socket>[];
    quiet.listen((s) {
      held.add(s);
      s.listen((_) {}, onError: (_) {});
    });
    addTearDown(() async {
      for (final s in held) {
        s.destroy();
      }
      await quiet.close();
    });
    proxy.apply(
      ProxySettings(
        enabled: true,
        kind: ProxyKind.socks5,
        host: '127.0.0.1',
        port: quiet.port,
      ),
    );
    final watch = Stopwatch()..start();
    final error = await DeepgramSpeechAdapter.openSocket(
      Uri.parse('wss://deepgram.example.test/v1/listen'),
      const {},
    ).then<Object?>((_) => null, onError: (Object e) => e);
    expect(watch.elapsed, lessThan(DeepgramSpeechAdapter.socketTimeout));
    expect(proxyExceptionIn(error)?.kind, ProxyFailureKind.noAnswer);
    expect(proxyExceptionIn(error)?.proxy, '127.0.0.1:${quiet.port}');
    expect(direct, isEmpty);
  }, timeout: const Timeout(Duration(seconds: 30)));
}
