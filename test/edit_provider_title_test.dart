import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A language provider's Edit dialog is titled as the cloud speech
/// provider's on the same page, "Edit provider" / "编辑服务商", not with the
/// card button's "Edit" / "编辑" (owner, 2026-11-25, SET-49 line 9 A).
void main() {
  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets("a language provider's Edit dialog is titled Edit provider "
        '(${locale.languageCode})', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = ProviderRepo(db);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p',
          name: 'Gateway',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.test',
          keyRef: 'key',
        ),
      );
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
          speechCatalogProvider.overrideWith((ref) async => const []),
          ocrCatalogProvider.overrideWith((ref) async => const []),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await container.read(providersControllerProvider.future);
      final l10n = lookupAppLocalizations(locale);
      await tester.pumpWidget(
        l10nProviderHost(container, const ProvidersScreen(), locale: locale),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gateway'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(TextButton, l10n.providerEdit).hitTestable(),
      );
      await tester.pumpAndSettle();

      final title = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(l10n.settingsVoiceEditProvider),
      );
      expect(title, findsOneWidget);
      expect(
        l10n.settingsVoiceEditProvider,
        locale.languageCode == 'en' ? 'Edit provider' : '编辑服务商',
      );
      // The card's button keeps its short label.
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(l10n.providerEdit),
        ),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox());
    });
  }
}
