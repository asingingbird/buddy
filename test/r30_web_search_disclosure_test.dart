import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// SET-35 line 1: each engine card's "API keys" and "Endpoint override"
/// headers open and close a panel, so a screen reader reads them as buttons
/// with their Collapsed or Expanded state, as Convert's history and Call's
/// feedback panels are read, and hears the state change on a tap.
void main() {
  late AppDatabase db;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('(${locale.languageCode}) the disclosures are buttons that '
        'say whether they are open', (tester) async {
      final semantics = tester.ensureSemantics();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ],
      );
      addTearDown(c.dispose);
      await c.read(searchConfigRepoProvider).setKeys('tavily', ['k1', 'k2']);
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(c, const WebSearchSettingsScreen(), locale: locale),
      );
      await tester.pumpAndSettle();
      final l10n = await AppLocalizations.delegate.load(locale);

      for (final label in [
        l10n.webSearchApiKeys,
        l10n.webSearchEndpointOverride,
      ]) {
        final header = find.text(label).first;
        expect(
          tester.getSemantics(header),
          isSemantics(
            isButton: true,
            hasExpandedState: true,
            isExpanded: false,
            hasTapAction: true,
          ),
          reason: '$label, closed',
        );
        await tester.tap(header);
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(header),
          isSemantics(
            isButton: true,
            hasExpandedState: true,
            isExpanded: true,
            hasTapAction: true,
          ),
          reason: '$label, open',
        );
        await tester.tap(header);
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(header),
          isSemantics(hasExpandedState: true, isExpanded: false),
          reason: '$label, closed again',
        );
      }
      semantics.dispose();
    });
  }
}
