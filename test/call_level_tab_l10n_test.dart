import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The call options sheet's LEVEL tab, measured on the rendered screen.
///
/// The tab's rows used to be titled `level.label` — a getter on the enum
/// returning 'Beginner' / 'Intermediate' / 'Advanced' — so a Chinese screen
/// showed three English headings above three Chinese descriptions that were
/// already localized. The getter is gone; the row reads the catalog.
///
/// Driven through the real sheet (open the options, switch to the Level tab)
/// rather than by calling the resolver, because a resolver that nothing calls is
/// exactly the state this used to be in.
void main() {
  Future<AppLocalizations> openLevelTab(
    WidgetTester tester, {
    required String locale,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    // Not disposed: the call screen holds a speech service this test does not
    // mock, and tearing the container down triggers its background teardown.

    await tester.binding.setSurfaceSize(const Size(600, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final l10n = await AppLocalizations.delegate.load(Locale(locale));
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const CallScreen(),
        locale: Locale(locale),
        scaffold: true,
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));

    // Open the consolidated options sheet, then its last tab. The control tile
    // captions its own label, so it is found by that text.
    await tester.tap(find.text(l10n.chatOptions));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text(l10n.callLevel));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    return l10n;
  }

  testWidgets('the zh level rows are titled in Chinese', (tester) async {
    final zh = await openLevelTab(tester, locale: 'zh');

    for (final level in CallLevel.values) {
      expect(
        find.text(callLevelTitle(zh, level)),
        findsOneWidget,
        reason: '$level must be titled through callLevelTitle',
      );
    }
    // The English titles the enum used to carry appear nowhere.
    for (final gone in ['Beginner', 'Intermediate', 'Advanced']) {
      expect(
        find.text(gone),
        findsNothing,
        reason: '"$gone" was the enum label, not a catalog entry',
      );
    }
    // Each title sits above the description that was already localized, so the
    // two halves of a row now agree.
    expect(find.text(zh.callLevelBeginner), findsOneWidget);
    expect(find.text(zh.callLevelIntermediate), findsOneWidget);
    expect(find.text(zh.callLevelNative), findsOneWidget);
  });

  testWidgets('the en level rows still read as English', (tester) async {
    final en = await openLevelTab(tester, locale: 'en');

    expect(find.text('Beginner'), findsOneWidget);
    expect(find.text('Intermediate'), findsOneWidget);
    expect(find.text('Advanced'), findsOneWidget);
    expect(callLevelTitle(en, CallLevel.advanced), 'Advanced');
  });
}
