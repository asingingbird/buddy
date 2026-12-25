import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/provider_test_button.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/speech/cloud/adapters/deepgram_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Keys implements SecureKeyStore {
  @override
  Future<String?> read(String keyRef) async => 'saved-key';
  @override
  Future<bool> has(String keyRef) async => true;
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<void> delete(String keyRef) async {}
}

class _Http implements HttpClientAdapter {
  _Http(this.status, this.code);
  final int status;
  final String? code;
  final requests = <RequestOptions>[];
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString(
      jsonEncode(
        code == null ? {'key_id': 'authenticated'} : {'err_code': code},
      ),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  for (final scenario in [
    (status: 200, code: null, expected: 'Connected'),
    (status: 401, code: 'INVALID_AUTH', expected: 'invalid'),
    (status: 401, code: 'INSUFFICIENT_PERMISSIONS', expected: 'limited'),
    (status: 403, code: 'INSUFFICIENT_PERMISSIONS', expected: 'limited'),
  ]) {
    testWidgets('Deepgram speech ${scenario.status} ${scenario.code}', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final http = _Http(scenario.status, scenario.code);
      final dio = Dio()..httpClientAdapter = http;
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(_Keys()),
          cloudSpeechAdaptersProvider.overrideWithValue({
            'deepgram': DeepgramSpeechAdapter(dio: dio),
          }),
        ],
      );
      addTearDown(container.dispose);
      final key = TextEditingController(text: 'entered-key');
      final url = TextEditingController(text: 'https://api.deepgram.com');
      addTearDown(key.dispose);
      addTearDown(url.dispose);
      final provider = ent.Provider(
        id: 'dg',
        name: 'Deepgram',
        kind: ProviderKind.openAiCompatible,
        baseUrl: url.text,
        keyRef: 'key',
        extraHeaders: const {'x-voice-vendor': 'deepgram'},
      );
      await container.read(providersControllerProvider.future);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          ProviderTestButton(provider: provider, apiKey: key, baseUrl: url),
          scaffold: true,
        ),
      );
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();
      expect(
        http.requests.single.uri.toString(),
        'https://api.deepgram.com/v1/auth/token',
      );
      expect(
        http.requests.single.headers['Authorization'],
        'Token entered-key',
      );
      final result = tester.widget<ConnectionTestResult>(
        find.byType(ConnectionTestResult),
      );
      if (scenario.expected == 'invalid') {
        expect(result.ok, isFalse);
        expect(result.message, contains('API key'));
        expect(result.message, isNot(contains('Connected')));
      } else if (scenario.expected == 'limited') {
        expect(result.ok, isTrue);
        expect(
          result.message,
          'Authenticated, but this key has limited permissions.',
        );
      } else {
        expect(result.message, 'Connected');
      }
    });
  }
  test(
    'Deepgram credential check preserves relay origin, port, prefix and headers',
    () async {
      final http = _Http(200, null);
      final adapter = DeepgramSpeechAdapter(
        dio: Dio()..httpClientAdapter = http,
      );
      final result = await adapter.probeCredentials(
        const CloudSpeechConfig(
          baseUrl: 'https://relay.example:9443/deepgram/',
          apiKey: 'key',
          apiName: '',
          extraHeaders: {'x-relay-route': 'deepgram', 'Authorization': 'wrong'},
        ),
      );
      expect(result.ok, isTrue);
      expect(
        http.requests.single.uri.toString(),
        'https://relay.example:9443/deepgram/v1/auth/token',
      );
      expect(http.requests.single.headers['x-relay-route'], 'deepgram');
      expect(http.requests.single.headers['Authorization'], 'Token key');
    },
  );

  // "Connected" must vouch for the address the app then uses: Test, Browse,
  // read-aloud and dictation keep the Base URL's scheme, port and prefix.
  for (final (base, rest, socket) in [
    (
      'https://relay.example:9443/deepgram/',
      'https://relay.example:9443/deepgram/v1',
      'wss://relay.example:9443/deepgram/v1',
    ),
    (
      'http://localhost:8080',
      'http://localhost:8080/v1',
      'ws://localhost:8080/v1',
    ),
    (
      'https://api.deepgram.com/v1',
      'https://api.deepgram.com/v1',
      'wss://api.deepgram.com/v1',
    ),
  ]) {
    test('Deepgram Test and every speech route use $base alike', () async {
      final http = _Http(200, null);
      Uri? listen;
      final adapter = DeepgramSpeechAdapter(
        dio: Dio()..httpClientAdapter = http,
        connect: (uri, _) async {
          listen = uri;
          throw StateError('not dialled in tests');
        },
      );
      final cfg = CloudSpeechConfig(
        baseUrl: base,
        apiKey: 'key',
        apiName: 'aura-2-zeus-en',
      );

      await adapter.probeCredentials(cfg);
      await adapter.listModels(cfg);
      await adapter.synthesize('hello', cfg);
      await adapter.transcribe(const Stream.empty(), cfg).toList();

      String address(Uri uri) => '${uri.scheme}://${uri.authority}${uri.path}';
      expect(http.requests.map((r) => address(r.uri)), [
        '$rest/auth/token',
        '$rest/models',
        '$rest/speak',
      ]);
      expect(address(listen!), '$socket/listen');
    });
  }
}
