import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Keys implements SecureKeyStore {
  @override
  Future<String?> read(String keyRef) async => 'key';
  @override
  Future<bool> has(String keyRef) async => true;
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<void> delete(String keyRef) async {}
}

class _Repo extends ProviderRepo {
  _Repo(super.db);
  bool fail = false;
  @override
  Future<void> upsertModel(ent.Model model) {
    if (fail) throw StateError('disk unavailable');
    return super.upsertModel(model);
  }

  @override
  Future<void> updateModelPreservingLearned(
    ent.Model model, {
    bool clearLearnedOverrides = false,
  }) {
    if (fail) throw StateError('disk unavailable');
    return super.updateModelPreservingLearned(
      model,
      clearLearnedOverrides: clearLearnedOverrides,
    );
  }
}

const _speech = ent.Provider(
  id: 'speech',
  name: 'Speech',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://api.openai.com',
  keyRef: 'key',
  extraHeaders: {'x-voice-vendor': 'openai'},
);

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final edit in [false, true]) {
      testWidgets(
        '${locale.languageCode} speech ${edit ? 'Edit' : 'Add'} requires a nonblank display name and saves it',
        (tester) async {
          await tester.binding.setSurfaceSize(const Size(900, 1400));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final db = AppDatabase(NativeDatabase.memory());
          addTearDown(db.close);
          final repo = _Repo(db);
          const provider = _speech;
          await repo.upsertProvider(provider);
          final model = ent.Model(
            id: 'm',
            providerId: provider.id,
            apiName: 'model-x',
            displayName: 'Existing',
            kind: ModelKind.stt,
          );
          if (edit) await repo.upsertModel(model);
          final scope = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              providerRepoProvider.overrideWithValue(repo),
              secureKeyStoreProvider.overrideWithValue(_Keys()),
            ],
          );
          addTearDown(scope.dispose);
          await scope.read(providersControllerProvider.future);
          final l10n = await AppLocalizations.delegate.load(locale);
          await tester.pumpWidget(
            l10nProviderHost(
              scope,
              const CloudSpeechModelsSection(),
              locale: locale,
              scaffold: true,
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Speech'));
          await tester.pumpAndSettle();
          await tester.tap(
            edit
                ? findTooltip(l10n.modelActionEdit)
                : find.text(l10n.providerModel),
          );
          await tester.pumpAndSettle();
          final name = find.widgetWithText(
            TextField,
            l10n.settingsVoiceDisplayName,
          );
          await tester.enterText(name, '   ');
          if (!edit) {
            await tester.enterText(
              find.widgetWithText(TextField, l10n.modelApiName),
              'model-x',
            );
          }
          await tester.pump();
          expect(find.text(l10n.modelDisplayNameRequired), findsOneWidget);
          expect(
            tester.widget<FormDialog>(find.byType(FormDialog)).submitEnabled,
            isFalse,
          );
          await tester.enterText(name, 'Friendly name');
          await tester.pump();
          expect(find.text(l10n.modelDisplayNameRequired), findsNothing);
          expect(
            tester.widget<FormDialog>(find.byType(FormDialog)).submitEnabled,
            isTrue,
          );
          await tester.tap(
            find.widgetWithText(
              FilledButton,
              edit ? l10n.actionSave : l10n.actionAdd,
            ),
          );
          await tester.pumpAndSettle();
          expect(
            (await repo.modelsFor(provider.id)).single.displayName,
            'Friendly name',
          );
          expect(find.byType(FormDialog), findsNothing);
        },
      );
    }
  }
}
