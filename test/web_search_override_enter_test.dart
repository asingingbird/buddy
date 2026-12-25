// Enter in Web access's Endpoint override field saves the address once
// (SET-54 line 13). The field had both onSubmitted and onEditingComplete
// calling the save, and Flutter calls both for one Done/Enter, so the address
// was written twice and "Saved override URL for …" raised twice.
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Counts the endpoint writes the screen makes.
class _CountingRepo extends SearchConfigRepo {
  _CountingRepo(super.settings, super.keys);

  final baseUrlWrites = <String?>[];

  @override
  Future<void> setBaseUrl(String engineId, String? url) {
    baseUrlWrites.add(url);
    return super.setBaseUrl(engineId, url);
  }
}

void main() {
  late AppDatabase db;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  testWidgets('Enter in the endpoint override field saves once', (
    tester,
  ) async {
    late _CountingRepo repo;
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        searchConfigRepoProvider.overrideWith(
          (ref) => repo = _CountingRepo(
            ref.watch(settingsRepoProvider),
            ref.watch(secureKeyStoreProvider),
          ),
        ),
      ],
    );
    addTearDown(c.dispose);
    final config = c.read(searchConfigRepoProvider);
    await config.setKeys('tavily', ['k1']);
    await config.setOverrideEnabled('tavily', true);
    final toasts = <String>[];
    c.listen(notificationToastSignalProvider, (_, _) {
      final t = c.read(notificationServiceProvider.notifier).pendingToast;
      toasts.add(t?.notice.message ?? '?');
    });
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(c, const WebSearchSettingsScreen()),
    );
    await tester.pumpAndSettle();
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    // The first engine card with a key is Tavily's: open its override.
    await tester.tap(find.text(l10n.webSearchEndpointOverride).first);
    await tester.pumpAndSettle();
    final field = find.byWidgetPredicate(
      (w) =>
          w is TextField &&
          (w.decoration?.hintText?.startsWith('https://') ?? false),
    );
    expect(field, findsWidgets);
    await tester.enterText(field.first, 'https://search.example.com/x');
    await tester.pump();
    toasts.clear();
    repo.baseUrlWrites.clear();

    await tester.testTextInput.receiveAction(TextInputAction.done);
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }

    expect(repo.baseUrlWrites, ['https://search.example.com/x']);
    expect(toasts, [l10n.webSearchOverrideSaved('Tavily')]);
    expect(
      await tester.runAsync(() => config.baseUrlTextFor('tavily')),
      'https://search.example.com/x',
    );
    // Enter keeps the field focused, as before: no blur save follows.
    final editable = tester.widget<EditableText>(
      find.descendant(of: field.first, matching: find.byType(EditableText)),
    );
    expect(editable.focusNode.hasFocus, isTrue);
    await tester.pumpWidget(const SizedBox());
  });
}
