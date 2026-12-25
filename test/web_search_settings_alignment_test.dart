import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/search/key_health.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/search/engine_health_provider.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The three rows of an engine card line up.
///
/// Each row leads with an icon: a 20pt drag handle in the header, 15pt icons on
/// "API keys" and "Endpoint override". Left-aligning three different widths put
/// their centres 2.5pt apart, and the differing gaps after them started the
/// engine name 13pt further right than the titles below — a visible step down
/// the card that no test could see, because every string was still present.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  /// Tavily with [keys]; [health] reports each key's state before the pump.
  Future<AppLocalizations> pump(
    WidgetTester tester, {
    List<String> keys = const ['k'],
    Map<String, SearchErrorKind> health = const {},
  }) async {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(c.dispose);
    // A key-based engine, so the keys and override sections both render.
    await c.read(searchConfigRepoProvider).setKeys('tavily', keys);
    final notifier = c.read(engineHealthProvider.notifier);
    for (final MapEntry(:key, :value) in health.entries) {
      notifier.report('tavily', keyFingerprint(key), value);
    }

    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const WebSearchSettingsScreen(),
        locale: const Locale('en'),
      ),
    );
    await tester.pumpAndSettle();
    return AppLocalizations.delegate.load(const Locale('en'));
  }

  testWidgets('the row icons share one centre line', (tester) async {
    await pump(tester);

    double centreOf(IconData icon) {
      final f = find.byIcon(icon);
      expect(f, findsWidgets, reason: 'expected a $icon in the engine card');
      return tester.getRect(f.first).center.dx;
    }

    final handle = centreOf(Icons.drag_indicator);
    final key = centreOf(Icons.key);
    final link = centreOf(Icons.link);

    expect(
      key,
      closeTo(handle, 0.5),
      reason: 'the key icon must sit on the drag handle\'s axis',
    );
    expect(
      link,
      closeTo(handle, 0.5),
      reason: 'the link icon must sit on the drag handle\'s axis',
    );
  });

  // Owner, 2026-11-11, SET-33.11 (recommended option): a key row's drag
  // handle sits in the card's 24 px icon column, and a hidden Recheck keeps
  // its place so an invalid key's ⊘ shares the rate-limited key's column.
  testWidgets('the key rows\' handles and status icons share the card\'s '
      'columns', (tester) async {
    final l10n = await pump(
      tester,
      keys: const ['healthy-key', 'limited-key', 'invalid-key'],
      health: const {
        'limited-key': SearchErrorKind.rateLimited,
        'invalid-key': SearchErrorKind.authInvalid,
      },
    );
    // Tavily, the engine with keys, comes first; open its key list.
    await tester.tap(find.text(l10n.webSearchApiKeys).first);
    await tester.pumpAndSettle();

    // Every engine header's handle, and one per Tavily key.
    final handles = find.byIcon(AppIcons.dragHandle);
    final count = handles.evaluate().length;
    expect(count, greaterThanOrEqualTo(4));
    final keyHandles = [
      for (var i = 0; i < count; i++)
        if (tester.getSize(handles.at(i)).width == 16) handles.at(i),
    ];
    expect(keyHandles, hasLength(3), reason: 'one 16 px handle per key');
    final axis = tester.getRect(handles.first).center.dx;
    for (var i = 0; i < count; i++) {
      expect(
        tester.getRect(handles.at(i)).center.dx,
        closeTo(axis, 0.5),
        reason: 'handle $i must sit on the header handle\'s axis',
      );
    }
    expect(
      tester.getRect(find.byIcon(AppIcons.keyBlocked)).center.dx,
      closeTo(
        tester.getRect(find.byIcon(AppIcons.keyRateLimited)).center.dx,
        0.5,
      ),
      reason: 'the invalid key\'s status icon must share the column',
    );
  });

  testWidgets('the engine name starts where the section titles do', (
    tester,
  ) async {
    final l10n = await pump(tester);

    double leftOf(Finder f) {
      expect(f, findsWidgets);
      return tester.getRect(f.first).left;
    }

    final name = leftOf(find.text('Tavily'));
    final keys = leftOf(find.text(l10n.webSearchApiKeys));
    final override = leftOf(find.text(l10n.webSearchEndpointOverride));

    expect(
      keys,
      closeTo(name, 0.5),
      reason: '"API keys" must start under the engine name',
    );
    expect(
      override,
      closeTo(name, 0.5),
      reason: '"Endpoint override" must start under the engine name',
    );
  });
}
