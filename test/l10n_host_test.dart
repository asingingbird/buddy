import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The shared host is what every widget test will pump a localized screen
/// through, so its own contract needs pinning: without the delegates a screen
/// that calls `AppLocalizations.of(context)` throws, and without a pinned locale
/// English assertions would depend on the machine's language.
void main() {
  /// A minimal screen that renders nothing but catalog copy.
  Widget copy() => Builder(
    builder: (context) => Text(AppLocalizations.of(context).generalTitle),
  );

  testWidgets('supplies the delegates a localized screen needs', (
    tester,
  ) async {
    await tester.pumpWidget(l10nHost(copy()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a bare MaterialApp cannot host one — which is why this exists', (
    tester,
  ) async {
    // `AppLocalizations.of` is non-nullable, so a missing delegate is a null
    // assertion at build time, not a quiet fall back to English. That is what
    // makes localizing a screen break its test with an error that looks
    // unrelated to the change, and what every migrated host now avoids.
    await tester.pumpWidget(MaterialApp(home: copy()));
    expect(tester.takeException(), isA<TypeError>());
  });

  testWidgets('defaults to English, so assertions do not follow the machine', (
    tester,
  ) async {
    await tester.pumpWidget(l10nHost(copy()));
    await tester.pumpAndSettle();
    expect(find.text('General'), findsOneWidget);
  });

  testWidgets('renders Chinese when the locale asks for it', (tester) async {
    await tester.pumpWidget(l10nHost(copy(), locale: const Locale('zh')));
    await tester.pumpAndSettle();
    expect(find.text('通用'), findsOneWidget);
    expect(find.text('General'), findsNothing);
  });

  testWidgets("Flutter's own widget copy switches too", (tester) async {
    // GlobalMaterialLocalizations has to be in the delegate list, or a date
    // picker / selection menu stays English inside an otherwise Chinese UI.
    await tester.pumpWidget(
      l10nHost(
        Builder(
          builder: (context) =>
              Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        locale: const Locale('zh'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('取消'), findsOneWidget);
  });

  testWidgets('every supported locale renders without falling back to the '
      'template', (tester) async {
    // gen-l10n gives an untranslated key the English template's text and
    // never throws, so the text shown is compared: generalTitle is
    // translated in every locale. That every key is translated is
    // l10n_catalog_test's check.
    final template = lookupAppLocalizations(const Locale('en')).generalTitle;
    for (final locale in AppLocalizations.supportedLocales) {
      await tester.pumpWidget(l10nHost(copy(), locale: locale));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '$locale threw');
      final shown = tester.widget<Text>(find.byType(Text)).data;
      expect(shown, lookupAppLocalizations(locale).generalTitle);
      if (locale.languageCode != 'en') {
        expect(shown, isNot(template), reason: '$locale fell back');
      }
    }
  });
}
