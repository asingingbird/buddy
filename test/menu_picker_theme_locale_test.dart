import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

enum _Lang { auto, en, zh }

/// XC-73.4 A (owner, 2026-11-30): a dropdown list left open while the
/// system turned dark kept its white panel under the dark theme's
/// near-white names (about 1.09:1), and a switch of the system's language
/// left its names in the old one. As on a resize (APP-24 line 1), an open
/// list closes when the system's theme or language changes; tapped again,
/// it opens in the new look.
void main() {
  String label(BuildContext context, _Lang lang) {
    final l10n = AppLocalizations.of(context);
    return switch (lang) {
      _Lang.auto => l10n.translateLangAuto,
      _Lang.en => l10n.translateLangEn,
      _Lang.zh => l10n.translateLangZh,
    };
  }

  final en = lookupAppLocalizations(const Locale('en'));
  final zh = lookupAppLocalizations(const Locale('zh'));

  /// Settings' pickers are fields, Translate's language lists pills.
  final styles = <String, Widget Function(BuildContext)>{
    'a pill (Translate)': (context) => MenuPickerField<_Lang>.pill(
      value: _Lang.auto,
      items: _Lang.values,
      itemLabel: (v) => label(context, v),
      onChanged: (_) {},
      width: 160,
    ),
    'a field (Settings)': (context) => MenuPickerField<_Lang>.field(
      label: 'Language',
      value: _Lang.auto,
      items: _Lang.values,
      itemLabel: (v) => label(context, v),
      onChanged: (_) {},
    ),
  };

  Future<void> pump(
    WidgetTester tester,
    Widget Function(BuildContext) field,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(
      MaterialApp(
        // The system's theme and language, as Buddy's defaults follow them.
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.only(top: 80, left: 40, right: 40),
            child: Align(
              alignment: Alignment.topLeft,
              child: Builder(builder: field),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The open list's rows.
  Finder rows(AppLocalizations l10n) => find.text(l10n.translateLangZh);

  for (final MapEntry(key: name, value: field) in styles.entries) {
    testWidgets('$name: an open list closes when the system turns dark, '
        'and opens again dark', (tester) async {
      await pump(tester, field);
      await tester.tap(find.text(en.translateLangAuto));
      await tester.pumpAndSettle();
      expect(rows(en), findsOneWidget);
      final light = Theme.of(tester.element(rows(en))).brightness;
      expect(light, Brightness.light);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(rows(en), findsNothing);
      expect(find.text(en.translateLangAuto), findsOneWidget);

      await tester.tap(find.text(en.translateLangAuto));
      await tester.pumpAndSettle();
      expect(rows(en), findsOneWidget);
      final context = tester.element(rows(en));
      final theme = Theme.of(context);
      expect(theme.brightness, Brightness.dark);
      // The panel is the dark menu's, so its names read.
      final panel = tester.widget<Material>(
        find.ancestor(
          of: rows(en),
          matching: find.byWidgetPredicate(
            (w) => w is Material && w.elevation == 8,
          ),
        ),
      );
      expect(panel.color, theme.menuTheme.style?.backgroundColor?.resolve({}));
    });

    testWidgets('$name: an open list closes when the system language '
        'changes, and opens again in it', (tester) async {
      await pump(tester, field);
      await tester.tap(find.text(en.translateLangAuto));
      await tester.pumpAndSettle();
      expect(rows(en), findsOneWidget);

      tester.platformDispatcher.localesTestValue = const [Locale('zh')];
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(rows(en), findsNothing);
      expect(rows(zh), findsNothing);
      expect(find.text(zh.translateLangAuto), findsOneWidget);

      await tester.tap(find.text(zh.translateLangAuto));
      await tester.pumpAndSettle();
      expect(rows(zh), findsOneWidget);
    });

    testWidgets('$name: a list stays open while the theme and language '
        'stay', (tester) async {
      await pump(tester, field);
      await tester.tap(find.text(en.translateLangAuto));
      await tester.pumpAndSettle();
      // The same brightness and language again: nothing to redraw.
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      await tester.pumpAndSettle();
      expect(rows(en), findsOneWidget);
    });
  }
}
