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

/// Every badge in an engine card's right-hand column is the same size.
///
/// Three different widgets sit there — the status pill (Ready / Off / Key
/// invalid), the API-keys badge (a count or "None") and the endpoint On/Off
/// badge — and they were sized independently: the pill by a floor, the badges
/// by a hardcoded 56. A card showed a 150pt pill stacked above two 56pt
/// badges on the same right edge.
///
/// `minWidth` alone did not do it: a floor pads the SHORT labels up but leaves
/// long ones at their natural width, so "On" rendered at 56 while "Ready" took
/// 83 and "None" 72 — four pill sizes down a column of engines.
///
/// The width is measured from the longest label the pill can ever show, per
/// language: the widest English state is "Key invalid", the widest Chinese one
/// is "已达上限", and a hardcoded number tuned to one clips or wastes space in
/// the other.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  /// Widths of EVERY badge in the right-hand column: the engine status pill,
  /// the API-keys badge and the endpoint On/Off badge.
  Future<List<double>> pillWidths(WidgetTester tester, Locale locale) async {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(c.dispose);
    // One engine ready (has a key), the rest not — so the screen renders both
    // the "Ready" and "Off" states at once.
    await c.read(searchConfigRepoProvider).setKeys('tavily', ['k']);

    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      l10nProviderHost(c, const WebSearchSettingsScreen(), locale: locale),
    );
    await tester.pumpAndSettle();

    final l10n = await AppLocalizations.delegate.load(locale);
    final widths = <double>[];
    for (final label in [
      l10n.statusReady, // engine status pill
      l10n.statusOff,
      l10n.actionNone, // API keys badge, with no keys
      l10n.statusOn, // endpoint override badge
    ]) {
      for (final e in find.text(label).evaluate()) {
        final box = find.ancestor(
          of: find.byWidget(e.widget),
          matching: find.byType(Container),
        );
        if (box.evaluate().isEmpty) continue;
        widths.add(tester.getSize(box.first).width);
      }
    }
    return widths;
  }

  testWidgets('all pills share one width in English', (tester) async {
    final widths = await pillWidths(tester, const Locale('en'));

    expect(
      widths.length,
      greaterThan(1),
      reason: 'need at least a Ready and an Off pill to compare',
    );
    for (final w in widths) {
      expect(w, closeTo(widths.first, 0.5));
    }
  });

  testWidgets('all pills share one width in Chinese', (tester) async {
    final widths = await pillWidths(tester, const Locale('zh'));

    expect(widths.length, greaterThan(1));
    for (final w in widths) {
      expect(w, closeTo(widths.first, 0.5));
    }
  });

  testWidgets('the width follows the language, not a hardcoded number', (
    tester,
  ) async {
    // Chinese labels are shorter here, so the pill should not carry English
    // padding around them.
    final en = (await pillWidths(tester, const Locale('en'))).first;
    await tester.pumpWidget(const SizedBox()); // reset between pumps
    final zh = (await pillWidths(tester, const Locale('zh'))).first;

    expect(
      en,
      isNot(closeTo(zh, 0.5)),
      reason: 'a fixed width would make both locales identical',
    );
  });
}
