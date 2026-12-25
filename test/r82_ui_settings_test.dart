import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/settings/font_picker_sheet.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/fonts/system_fonts.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/settings/ui_font_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  // SET-45 line 1: each font row is one named button for a screen reader,
  // and it had no tap action, so activating it did nothing.
  for (final locale in ['en', 'zh']) {
    testWidgets('SET-45.1: a screen reader can choose a font row, $locale', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          systemFontsProvider.overrideWith(
            (ref) async => SystemFonts.tidy(const [
              SystemFont('Noto Serif'),
              SystemFont('Noto Sans CJK SC', hasChinese: true),
            ]),
          ),
        ],
      );
      addTearDown(c.dispose);
      c.read(systemLocalesProvider.notifier).update([Locale(locale)]);
      tester.view.physicalSize = const Size(900, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: Consumer(
            builder: (context, ref, _) => MaterialApp(
              locale: Locale(ref.watch(appLocalizationsProvider).localeName),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: AppTheme.light(font: ref.watch(appFontProvider)),
              home: const GeneralSettingsScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final setting = find.byKey(const ValueKey('font-setting'));
      await tester.scrollUntilVisible(
        setting,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(setting);
      await tester.pumpAndSettle();
      expect(find.byType(FontPickerSheet), findsOneWidget);

      const family = 'Noto Sans CJK SC';
      final row = tester
          .getSemantics(find.byKey(const ValueKey('font-row:$family')))
          .getSemanticsData();
      expect(row.label, family);
      expect(row.flagsCollection.isButton, isTrue);
      expect(row.hasAction(SemanticsAction.tap), isTrue);

      tester.semantics.tap(find.semantics.byLabel(family));
      await tester.pumpAndSettle();
      expect(find.byType(FontPickerSheet), findsNothing);
      expect(c.read(uiFontFamilyProvider), family);
      expect(
        await SettingsRepo(db).getString(UiFontFamilyNotifier.key),
        family,
      );
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }
}
