import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/web/web_fetcher.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _SummaryLlm implements LlmService {
  int requests = 0;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) {
    requests++;
    return Stream.value(const TextDelta('{"tldr":"Readable page summary"}'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // These are real local HTTP tests, not widget tests with a mocked HttpClient.
  WidgetsFlutterBinding.ensureInitialized();

  final fixtures = <String, (String, List<int>)>{
    'Shift_JIS IBM extension': ('shift_jis', [0xfb, 0xfc]),
    'Shift_JIS trailing lead': ('shift_jis', [0x82]),
    'GB18030 cut-off four-byte sequence': ('gb18030', [0x90, 0x30, 0x81]),
    'ASCII high byte': ('us-ascii', [0xff]),
    'Windows-1252 undefined byte': ('windows-1252', [0x81]),
  };

  for (final fixture in fixtures.entries) {
    test('Summarize leaves Fetching for malformed ${fixture.key}', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requested = Completer<void>();
      final release = Completer<void>();
      server.listen((request) async {
        if (!requested.isCompleted) requested.complete();
        await release.future;
        request.response.headers.set(
          'content-type',
          'text/plain; charset=${fixture.value.$1}',
        );
        request.response.add([
          ...'Readable page text '.codeUnits,
          ...fixture.value.$2,
        ]);
        await request.response.close();
      });
      final fetcher = WebFetcher(
        resolve: (_) async => [InternetAddress('93.184.216.34')],
        connect: (address, port, host) {
          if (port == 443) {
            throw const SocketException('test fixture serves HTTP only');
          }
          return Socket.startConnect(InternetAddress.loopbackIPv4, server.port);
        },
      );
      final db = AppDatabase(NativeDatabase.memory());
      final llm = _SummaryLlm();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          webFetcherProvider.overrideWithValue(fetcher),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final ctl = c.read(scribeControllerProvider.notifier);
      await pumpEventQueue();
      await c.read(scribeModelProvider.notifier).set('p/m');
      final id = c.read(scribeControllerProvider).entries.single.id;
      ctl.rename(id, 'Page summary');
      ctl.setInput(id, 'http://example.test/page');
      final running = ctl.run(id);
      await requested.future;
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      var entry = c.read(scribeControllerProvider).entries.single;
      expect(entry.phase, ScribePhase.working);
      expect(entry.status, l10n.scribeStatusFetching);

      release.complete();
      await running;
      await pumpEventQueue();
      entry = c.read(scribeControllerProvider).entries.single;
      expect(entry.phase, ScribePhase.done);
      expect(entry.status, isNull);
      expect(entry.error, isNull);
      expect(entry.summary?.tldr, 'Readable page summary');
      expect(entry.output, isEmpty);
      expect(llm.requests, 1);
    });
  }
}
