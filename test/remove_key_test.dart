// Edit provider's Remove key (owner, 2026-11-30, REMOVE-KEY A): a saved key
// of an OpenAI-compatible provider is removed only when Save is pressed;
// the provider then behaves like one added without a key.
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/widgets/missing_key_banner.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String ref) async => values[ref];
  @override
  Future<void> write(String ref, String value) async => values[ref] = value;
  @override
  Future<void> delete(String ref) async => values.remove(ref);
  @override
  Future<bool> has(String ref) async => values.containsKey(ref);
}

class _FakeChat extends APIClient {
  ProviderCredentials? lastCreds;
  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;
  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    lastCreds = creds;
    yield const StreamDone(FinishReason.stop);
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials c, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}

const _keyed = ent.Provider(
  id: 'p',
  name: 'Ollama',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://gateway.example.com/v1',
  keyRef: 'p.key',
  keyPreview: '••••cret',
);

void main() {
  late AppDatabase db;
  late _Keys keys;
  late ProviderContainer container;

  Future<void> setUpWith(ent.Provider provider, {bool keySaved = true}) async {
    db = AppDatabase(NativeDatabase.memory());
    keys = _Keys();
    if (keySaved) keys.values[provider.keyRef] = 'sk-secret';
    final repo = ProviderRepo(db);
    await repo.upsertProvider(provider);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        secureKeyStoreProvider.overrideWithValue(keys),
        speechCatalogProvider.overrideWith((ref) async => const []),
        ocrCatalogProvider.overrideWith((ref) async => const []),
      ],
    );
    await container.read(providersControllerProvider.future);
  }

  Future<ent.Provider> only() async => (await container.read(
    providersControllerProvider.future,
  )).providers.firstWhere((p) => p.id == 'p');

  /// The API key field's placeholder (the key field is the third).
  String? keyHint(WidgetTester tester) => tester
      .widget<TextField>(find.byType(TextField).at(2))
      .decoration
      ?.hintText;

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  test('removeKey saves it as a key-less provider at a plain-HTTP LAN address '
      'and deletes the key; it then sends no Authorization', () async {
    await setUpWith(_keyed);
    final ctl = container.read(providersControllerProvider.notifier);
    // Kept, the key still refuses the plain-HTTP address.
    await expectLater(
      ctl.updateProvider(
        _keyed,
        name: 'Ollama',
        baseUrl: 'http://192.168.1.10:11434/v1',
      ),
      throwsA(anything),
    );
    expect(keys.values['p.key'], 'sk-secret');

    await ctl.updateProvider(
      _keyed,
      name: 'Ollama',
      baseUrl: 'http://192.168.1.10:11434/v1',
      removeKey: true,
    );
    final p = await only();
    expect(p.baseUrl, 'http://192.168.1.10:11434/v1');
    expect(p.keyless, isTrue);
    expect(p.keyRef, '');
    expect(p.keyPreview, '');
    expect(keys.values, isEmpty);
    expect(MissingKeyBanner.keylessAmong([p]), isEmpty);

    await ProviderRepo(db).upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'llama',
        displayName: 'Llama',
      ),
    );
    final fake = _FakeChat();
    await LlmService(
          adapters: {ProviderKind.openAiCompatible: fake},
          providers: ProviderRepo(db),
          keys: keys,
          attachments: AttachmentStore(db),
        )
        .chat(
          const ChatTurnRequest(
            modelRef: 'p/m',
            messages: [
              Message(role: Role.user, parts: [TextPart('hello')]),
            ],
          ),
        )
        .drain<void>();
    final creds = fake.lastCreds!;
    expect(creds.hasKey, isFalse);
    final requests = <RequestOptions>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: <String, Object?>{'data': <Object?>[]},
              ),
            );
          },
        ),
      );
    await OpenAiAdapter(
      dio: dio,
      kind: ProviderKind.openAiCompatible,
    ).probe(creds);
    expect(requests, isNotEmpty);
    expect(requests.first.uri.host, '192.168.1.10');
    expect(
      requests.every((r) => !r.headers.containsKey('Authorization')),
      isTrue,
    );
  });

  test('a key typed in the same save replaces instead of removing', () async {
    await setUpWith(_keyed);
    await container
        .read(providersControllerProvider.notifier)
        .updateProvider(
          _keyed,
          name: 'Ollama',
          baseUrl: _keyed.baseUrl,
          newKey: 'sk-new',
          removeKey: true,
        );
    expect((await only()).keyRef, 'p.key');
    expect(keys.values['p.key'], 'sk-new');
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final lang = locale.languageCode;

    Future<void> openEdit(WidgetTester tester) async {
      final l10n = lookupAppLocalizations(locale);
      await tester.pumpWidget(
        l10nProviderHost(container, const ProvidersScreen(), locale: locale),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ollama'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(TextButton, l10n.providerEdit).hitTestable(),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('Remove key then Save deletes the key ($lang)', (tester) async {
      await setUpWith(_keyed);
      final l10n = lookupAppLocalizations(locale);
      await openEdit(tester);
      expect(find.text(l10n.providerKeyRemove), findsOneWidget);
      expect(find.text(l10n.providerKeyKeep), findsNothing);
      expect(keyHint(tester), '••••cret');
      await tester.tap(find.text(l10n.providerKeyRemove));
      await tester.pumpAndSettle();
      expect(find.text(l10n.providerKeyKeep), findsOneWidget);
      expect(keyHint(tester), l10n.providerKeyNotSet);
      // Nothing is deleted before Save.
      expect(keys.values['p.key'], 'sk-secret');
      await tester.enterText(
        find.widgetWithText(TextField, 'https://gateway.example.com/v1'),
        'http://192.168.1.10:11434/v1',
      );
      await tester.tap(find.text(l10n.providerSubmitSave));
      await tester.pumpAndSettle();
      expect(keys.values, isEmpty);
      expect((await only()).keyless, isTrue);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Keep key undoes it, Cancel keeps the key ($lang)', (
      tester,
    ) async {
      await setUpWith(_keyed);
      final l10n = lookupAppLocalizations(locale);
      await openEdit(tester);
      await tester.tap(find.text(l10n.providerKeyRemove));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.providerKeyKeep));
      await tester.pumpAndSettle();
      expect(find.text(l10n.providerKeyRemove), findsOneWidget);
      expect(keyHint(tester), '••••cret');
      await tester.tap(find.text(l10n.providerKeyRemove));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.actionCancel));
      await tester.pumpAndSettle();
      expect(keys.values['p.key'], 'sk-secret');
      final p = await only();
      expect(p.keyRef, 'p.key');
      expect(p.keyPreview, '••••cret');
      await tester.pumpWidget(const SizedBox());
    });

    // A restore without keys leaves a key slot with no key (keyRef set, no
    // preview, nothing stored): Remove key is offered there too, and Save
    // makes it key-less (owner, 2026-11-30, SET-57.10 A).
    testWidgets('a provider restored without its key offers Remove key; Save '
        'at a LAN address makes it key-less ($lang)', (tester) async {
      const restored = ent.Provider(
        id: 'p',
        name: 'Ollama',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'http://localhost:11434/v1',
        keyRef: 'p.key',
      );
      await setUpWith(restored, keySaved: false);
      expect((await only()).keyless, isFalse);
      final l10n = lookupAppLocalizations(locale);
      await openEdit(tester);
      expect(keyHint(tester), l10n.providerKeyNotSet);
      expect(find.text(l10n.providerKeyRemove), findsOneWidget);
      await tester.tap(find.text(l10n.providerKeyRemove));
      await tester.pumpAndSettle();
      expect(find.text(l10n.providerKeyKeep), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'http://localhost:11434/v1'),
        'http://192.168.1.10:11434/v1',
      );
      await tester.tap(find.text(l10n.providerSubmitSave));
      await tester.pumpAndSettle();
      final p = await only();
      expect(p.baseUrl, 'http://192.168.1.10:11434/v1');
      expect(p.keyless, isTrue);
      expect(p.keyRef, '');
      expect(MissingKeyBanner.keylessAmong([p]), isEmpty);
      await tester.pumpWidget(const SizedBox());

      // A chat then goes without a key, not "no API key configured".
      await tester.runAsync(() async {
        await ProviderRepo(db).upsertModel(
          const ent.Model(
            id: 'm',
            providerId: 'p',
            apiName: 'llama',
            displayName: 'Llama',
          ),
        );
        final fake = _FakeChat();
        await LlmService(
              adapters: {ProviderKind.openAiCompatible: fake},
              providers: ProviderRepo(db),
              keys: keys,
              attachments: AttachmentStore(db),
            )
            .chat(
              const ChatTurnRequest(
                modelRef: 'p/m',
                messages: [
                  Message(role: Role.user, parts: [TextPart('hello')]),
                ],
              ),
            )
            .drain<void>();
        expect(fake.lastCreds!.hasKey, isFalse);
      });
    });

    testWidgets('no Remove key where the kind needs a key or there is no '
        'key slot ($lang)', (tester) async {
      await setUpWith(
        const ent.Provider(
          id: 'p',
          name: 'Ollama',
          kind: ProviderKind.openai,
          baseUrl: 'https://api.openai.com/v1',
          keyRef: 'p.key',
          keyPreview: '••••cret',
        ),
      );
      final l10n = lookupAppLocalizations(locale);
      await openEdit(tester);
      expect(find.text(l10n.providerKeyRemove), findsNothing);
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await db.close();
      await setUpWith(
        const ent.Provider(
          id: 'p',
          name: 'Ollama',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'http://192.168.1.10:11434/v1',
          keyRef: '',
        ),
      );
      await openEdit(tester);
      expect(find.text(l10n.providerKeyRemove), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
