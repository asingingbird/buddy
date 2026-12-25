// Add provider for a model server on another computer (owner, 2026-11-29,
// LAN-HTTP C): an OpenAI-compatible server is added with no API key at its
// plain-HTTP local network address, and a key there is refused with the
// rule's words, in English and Chinese.
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/provider_connection_fields.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  const lan = 'http://192.168.1.10:11434/v1';

  for (final language in ['en', 'zh']) {
    testWidgets('an OpenAI-compatible server on the local network is added '
        'with no key; a key there is refused ($language)', (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
          ocrCatalogProvider.overrideWith((ref) async => const []),
          speechCatalogProvider.overrideWith((ref) async => const []),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await tester.runAsync(db.close);
      });
      await tester.binding.setSurfaceSize(const Size(1000, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final locale = Locale(language);
      final l10n = await AppLocalizations.delegate.load(locale);
      await tester.pumpWidget(
        l10nProviderHost(c, const ProvidersScreen(), locale: locale),
      );
      await tester.pumpAndSettle();

      Future<ProviderConnectionFields> openAdd() async {
        await tester.tap(find.byIcon(AppIcons.add).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text(l10n.providerAdd).last);
        await tester.pumpAndSettle();
        return tester.widget<ProviderConnectionFields>(
          find.byType(ProviderConnectionFields),
        );
      }

      FilledButton add() => tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, l10n.providerSubmitAdd),
      );

      var fields = await openAdd();
      fields.baseUrl.text = lan;
      fields.onChanged?.call();
      await tester.pump();
      // OpenAI's own API still needs its key.
      expect(add().onPressed, isNull);
      await tester.tap(
        find.byWidgetPredicate((w) => w is MenuPickerField<ProviderKind>),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.providerKindOpenAiCompatible).last);
      await tester.pumpAndSettle();
      expect(add().onPressed, isNotNull);
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.providerSubmitAdd),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FormDialog), findsNothing);
      final saved = await tester.runAsync(
        () async => (await ProviderRepo(
          db,
        ).allProviders()).where((p) => p.id != ent.kLocalProviderId).toList(),
      );
      expect(saved, hasLength(1));
      expect(saved!.single.baseUrl, lan);
      expect(saved.single.keyless, isTrue);
      expect(c.read(notificationServiceProvider), isEmpty);

      // With a key the same address asks for HTTPS, in the rule's words.
      fields = await openAdd();
      await tester.tap(
        find.byWidgetPredicate((w) => w is MenuPickerField<ProviderKind>),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.providerKindOpenAiCompatible).last);
      await tester.pumpAndSettle();
      fields.baseUrl.text = lan;
      fields.apiKey.text = 'sk-local';
      fields.onChanged?.call();
      await tester.pump();
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.providerSubmitAdd),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FormDialog), findsOneWidget);
      // The rule names the forms that count (owner, 2026-11-30, SET-57.16
      // A).
      expect(
        l10n.endpointInsecureRefused,
        language == 'en'
            ? 'Remote servers need HTTPS. HTTP works only for localhost, and, '
                  'with no API key, for a local network IP address (such as '
                  '192.168.1.10) or a name ending in .local.'
            : '远程服务器需使用 HTTPS。HTTP 仅限 localhost，以及未设置 API 密钥的'
                  '局域网 IP 地址（如 192.168.1.10）或以 .local 结尾的名称。',
      );
      expect(
        c.read(notificationServiceProvider).first.message,
        l10n.endpointInsecureRefused,
      );
      await tester.tap(find.widgetWithText(TextButton, l10n.actionCancel));
      await tester.pumpAndSettle();

      // A key-less server on the network named without .local isn't one
      // the rule counts, and the refusal says which forms are (owner,
      // 2026-11-30, SET-57.16 A): its IP address, or a .local name.
      c.read(notificationServiceProvider.notifier).clearAll();
      fields = await openAdd();
      await tester.tap(
        find.byWidgetPredicate((w) => w is MenuPickerField<ProviderKind>),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.providerKindOpenAiCompatible).last);
      await tester.pumpAndSettle();
      fields.baseUrl.text = 'http://nas.lan:11434/v1';
      fields.onChanged?.call();
      await tester.pump();
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.providerSubmitAdd),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FormDialog), findsOneWidget);
      final refusal = c.read(notificationServiceProvider).first.message;
      expect(refusal, l10n.endpointInsecureRefused);
      expect(refusal, contains('192.168.1.10'));
      expect(refusal, contains('.local'));
      await tester.tap(find.widgetWithText(TextButton, l10n.actionCancel));
      await tester.pumpAndSettle();
    });
  }
}
