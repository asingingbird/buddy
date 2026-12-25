import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/provider_test_button.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/services/credentials/provider_credentials_service.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/ui/widgets/provider_connection_fields.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _FailingKeys implements SecureKeyStore {
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<bool> has(String keyRef) async => false;
  @override
  Future<void> write(String keyRef, String secret) async =>
      throw StateError('keychain unavailable');
  @override
  Future<void> delete(String keyRef) async =>
      throw StateError('keychain unavailable');
}

class _ProbeCredentials extends ProviderCredentialsService {
  _ProbeCredentials(super.store);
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

void main() {
  testWidgets(
    'cloud Edit Test resolves a blank URL to the same vendor default as Save',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final credentials = _ProbeCredentials(_FailingKeys());
      final scope = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerCredentialsServiceProvider.overrideWithValue(credentials),
        ],
      );
      final provider = const ent.Provider(
        id: 'speech',
        name: 'My cloud voice',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://relay.example',
        keyRef: 'key',
        extraHeaders: {'x-voice-vendor': 'elevenlabs'},
      );
      await scope.read(providerRepoProvider).upsertProvider(provider);
      await scope.read(providersControllerProvider.future);
      await tester.pumpWidget(
        l10nProviderHost(
          scope,
          const CloudSpeechModelsSection(),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('My cloud voice'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byType(ProviderTestButton)).dy -
            tester.getBottomLeft(find.byType(ProviderConnectionFields)).dy,
        8,
      );
      await tester.enterText(find.byType(TextField).at(1), 'not a URL');
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byType(TextField).at(1))
            .decoration
            ?.errorText,
        isNull,
      );
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
            .onPressed,
        isNotNull,
      );
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Test connection'),
            )
            .onPressed,
        isNotNull,
      );
      await tester.enterText(find.byType(TextField).at(1), '');
      await tester.pump();
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();
      expect(credentials.testedUrl, 'https://api.elevenlabs.io');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(
        (await scope.read(providerRepoProvider).allProviders())
            .singleWhere((p) => p.id == 'speech')
            .baseUrl,
        credentials.testedUrl,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      scope.dispose();
      await db.close();
    },
  );
  testWidgets(
    'cloud speech Add reports keychain failure instead of silently closing',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final scope = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(_FailingKeys()),
        ],
      );
      await tester.pumpWidget(
        l10nProviderHost(
          scope,
          const CloudSpeechModelsSection(),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add cloud provider'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'key');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.text('Could not add the provider. Please try again.'),
        findsOneWidget,
      );
      expect(
        (await scope.read(providerRepoProvider).allProviders()).where(
          (p) => p.extraHeaders.containsKey('x-voice-vendor'),
        ),
        isEmpty,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      scope.dispose();
      await db.close();
    },
  );
}
