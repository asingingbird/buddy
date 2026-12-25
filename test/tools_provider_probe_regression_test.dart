import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/provider_test_button.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/credentials/provider_credentials_service.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Keys implements SecureKeyStore {
  String? value;
  @override
  Future<String?> read(String keyRef) async => value;
  @override
  Future<void> write(String keyRef, String secret) async {
    value = secret;
  }

  @override
  Future<void> delete(String keyRef) async {
    value = null;
  }

  @override
  Future<bool> has(String keyRef) async => value != null;
}

class _Adapter implements APIClient {
  var requests = 0;
  ProviderProbeResult result = const ProviderProbeResult(ok: true);
  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials credentials, {
    CancelToken? cancelToken,
  }) async {
    requests++;
    return result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CaptureCredentials extends ProviderCredentialsService {
  _CaptureCredentials(super.store);
  String? testedUrl;
  @override
  Future<ProviderProbeResult> probeEdit(
    APIClient adapter,
    ent.Provider provider, {
    required String enteredKey,
    required String baseUrl,
    CloudSpeechAdapter? speechAdapter,
    LlmCancelToken? cancelToken,
  }) async {
    testedUrl = baseUrl;
    return const ProviderProbeResult(ok: true);
  }
}

class _FailedCatalog extends ProvidersController {
  @override
  Future<ProvidersState> build() async =>
      throw StateError('local database read failed');
}

const _provider = ent.Provider(
  id: 'p',
  name: 'OpenAI',
  kind: ProviderKind.openai,
  baseUrl: 'https://old.example',
  keyRef: 'key',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'missing Test and Browse credentials are typed without a network request',
    () async {
      final keys = _Keys();
      final service = ProviderCredentialsService(keys);
      final adapter = _Adapter();
      final edit = await service.probeEdit(
        adapter,
        _provider,
        enteredKey: '',
        baseUrl: 'https://api.openai.com',
      );
      final browse = await service.probe(adapter, _provider);
      for (final result in [edit, browse]) {
        expect(result, isA<FailedProviderProbe>());
        expect(
          (result as FailedProviderProbe).error.kind,
          LlmErrorKind.authMissing,
        );
      }
      expect(adapter.requests, 0);
      keys.value = 'stored';
      adapter.result = const FailedProviderProbe(
        LlmError(LlmErrorKind.authInvalid, 'invalid API key', httpStatus: 400),
      );
      await expectLater(
        service.models(adapter, _provider),
        throwsA(
          isA<LlmError>().having(
            (e) => e.kind,
            'kind',
            LlmErrorKind.authInvalid,
          ),
        ),
      );
    },
  );

  test('empty compatible LLM endpoint fails before any HTTP request', () async {
    final dio = Dio();
    var requests = 0;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          requests++;
          handler.reject(DioException(requestOptions: request));
        },
      ),
    );
    final service = ProviderCredentialsService(_Keys()..value = 'secret');
    const provider = ent.Provider(
      id: 'compatible',
      name: 'Gateway',
      kind: ProviderKind.openAiCompatible,
      baseUrl: '',
      keyRef: 'key',
    );
    await expectLater(
      service.probe(
        OpenAiAdapter(dio: dio, kind: ProviderKind.openAiCompatible),
        provider,
      ),
      throwsA(
        isA<LlmError>().having((e) => e.kind, 'kind', LlmErrorKind.badRequest),
      ),
    );
    expect(requests, 0);
    dio.close();
  });

  testWidgets('empty compatible Edit Test reports its missing destination', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(_Keys()..value = 'secret'),
      ],
    );
    final key = TextEditingController();
    final url = TextEditingController();
    addTearDown(() async {
      key.dispose();
      url.dispose();
      c.dispose();
      await db.close();
    });
    const provider = ent.Provider(
      id: 'compatible',
      name: 'Gateway',
      kind: ProviderKind.openAiCompatible,
      baseUrl: '',
      keyRef: 'key',
    );
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Scaffold(
          body: ProviderTestButton(
            provider: provider,
            apiKey: key,
            baseUrl: url,
            defaultBaseUrl: '',
          ),
        ),
      ),
    );
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();
    final result = tester.widget<ConnectionTestResult>(
      find.byType(ConnectionTestResult),
    );
    final l10n = AppLocalizations.of(
      tester.element(find.byType(ConnectionTestResult)),
    );
    expect(result.ok, isFalse);
    expect(result.message, l10n.providerBaseUrlInvalid);
    expect(find.text('Connected'), findsNothing);
  });

  testWidgets('Add Test with no API key gives localized key advice', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(_Keys()),
        speechCatalogProvider.overrideWith((ref) async => const []),
        ocrCatalogProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await tester.pumpWidget(l10nProviderHost(c, const ProvidersScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(AppIcons.add).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add provider').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.errorAuthMissing), findsOneWidget);
    expect(find.text(l10n.errorGeneral), findsNothing);
  });

  testWidgets(
    'cleared Edit Test uses Save default and partial URL remains testable',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final service = _CaptureCredentials(_Keys());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerCredentialsServiceProvider.overrideWithValue(service),
        ],
      );
      final key = TextEditingController(text: 'key');
      final url = TextEditingController();
      addTearDown(() async {
        key.dispose();
        url.dispose();
        c.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          Scaffold(
            body: ProviderTestButton(
              provider: _provider,
              apiKey: key,
              baseUrl: url,
            ),
          ),
        ),
      );
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();
      expect(service.testedUrl, defaultBaseUrlFor(_provider.kind));
      await c.read(providerRepoProvider).upsertProvider(_provider);
      await c
          .read(providersControllerProvider.notifier)
          .updateProvider(_provider, name: _provider.name, baseUrl: '');
      final saved = (await c.read(providerRepoProvider).allProviders())
          .singleWhere((p) => p.id == _provider.id);
      expect(service.testedUrl, saved.baseUrl);
      url.text = 'not a URL';
      await tester.pump();
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Test connection'),
            )
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();
      expect(service.testedUrl, 'not a URL');
      url.clear();
      await tester.pump();
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Test connection'),
            )
            .onPressed,
        isNotNull,
      );
    },
  );
  testWidgets(
    'Edit Test with no stored or typed key explains the missing key',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(_Keys()),
        ],
      );
      final key = TextEditingController();
      final url = TextEditingController();
      addTearDown(() async {
        key.dispose();
        url.dispose();
        c.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          Scaffold(
            body: ProviderTestButton(
              provider: _provider,
              apiKey: key,
              baseUrl: url,
            ),
          ),
        ),
      );
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(find.text(l10n.errorAuthMissing), findsOneWidget);
      expect(find.text(l10n.errorGeneral), findsNothing);
    },
  );

  testWidgets(
    'local catalog failure is not called a connection failure in Chinese',
    (tester) async {
      final c = ProviderContainer(
        overrides: [
          providersControllerProvider.overrideWith(_FailedCatalog.new),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const ProvidersScreen(),
          locale: const Locale('zh'),
        ),
      );
      await tester.pumpAndSettle();
      final l10n = await AppLocalizations.delegate.load(const Locale('zh'));
      expect(find.text(l10n.modelCatalogLoadFailed), findsOneWidget);
      expect(find.text(l10n.providerTestFailed), findsNothing);
    },
  );
}
