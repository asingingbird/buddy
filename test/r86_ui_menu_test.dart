import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_language_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// MENU-2 A (owner, 2026-11-19): a row's ⋮ menu (`MoreActionsMenu`) takes
/// the open Language list's look (Settings → General → Language): its 10 px
/// panel and 10 px row highlights, where the menu had 16 px from R4 A, and
/// its regular 14 px words in the app's ink, where the menu's were medium.
/// Measured on the Workshop's sessions, the ⋮ menu every build has.
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  late AppDatabase db;
  late ProviderContainer c;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  void window(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
    await c.read(providersControllerProvider.future);
    await c
        .read(sessionRepoProvider)
        .upsertSession(
          const SessionRow(
            id: 'w0',
            kind: SessionKind.workshop,
            title: 'Coach',
            createdAt: 1,
            updatedAt: 10,
          ),
        );
  });

  Future<void> host(
    WidgetTester tester,
    Widget home,
    Locale locale, {
    bool dark = false,
  }) async {
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        home,
        locale: locale,
        theme: dark ? AppTheme.dark() : AppTheme.light(),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The raised panel an open list's or menu's [item] is drawn on.
  Material panelOf(Finder item) =>
      find
              .ancestor(of: item, matching: find.byType(Material))
              .evaluate()
              .firstWhere((e) => (e.widget as Material).elevation > 0)
              .widget
          as Material;

  BorderRadiusGeometry? panelRadius(Material m) =>
      m.borderRadius ?? (m.shape as RoundedRectangleBorder?)?.borderRadius;

  InkWell inkOf(WidgetTester tester, Finder item) => tester.widget<InkWell>(
    find.ancestor(of: item, matching: find.byType(InkWell)).first,
  );

  BorderRadiusGeometry? inkRadius(InkWell ink) =>
      ink.borderRadius ??
      (ink.customBorder as RoundedRectangleBorder?)?.borderRadius;

  TextStyle styleOf(WidgetTester tester, Finder text) =>
      tester.renderObject<RenderParagraph>(text).text.style!;

  Rect rectOf(WidgetTester tester, Finder item) => tester.getRect(
    find.ancestor(of: item, matching: find.byType(InkWell)).first,
  );

  /// The open Language list: its panel, an unselected row's highlight, its
  /// words, and its rows' height and pitch.
  Future<
    ({
      BorderRadiusGeometry? panel,
      BorderRadiusGeometry? row,
      TextStyle words,
      double height,
      double pitch,
    })
  >
  language(WidgetTester tester, Locale locale) async {
    await host(tester, const GeneralSettingsScreen(), locale);
    final pill = find.byType(MenuPickerField<UiLanguage>);
    await tester.scrollUntilVisible(
      pill,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(pill);
    await tester.pumpAndSettle();
    final en = find.text(UiLanguage.en.label);
    final zh = find.text(UiLanguage.zh.label);
    final measured = (
      panel: panelRadius(panelOf(en)),
      row: inkRadius(inkOf(tester, en)),
      words: styleOf(tester, en),
      height: rectOf(tester, en).height,
      pitch: rectOf(tester, zh).top - rectOf(tester, en).top,
    );
    await tester.pumpWidget(const SizedBox());
    return measured;
  }

  for (final size in const [Size(390, 844), Size(1280, 800)]) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      testWidgets('${size.width.toInt()} ${locale.languageCode}: the ⋮ menu '
          'is drawn as the Language list', (tester) async {
        window(tester, size);
        await seed(tester);
        final list = await language(tester, locale);
        // The Language list itself, as the owner sees it.
        expect(list.panel, BorderRadius.circular(AppRadius.sm));
        expect(list.row, BorderRadius.circular(AppRadius.sm));
        expect(list.words.fontWeight, FontWeight.w400);

        await host(
          tester,
          Scaffold(
            body: WorkshopSessionsDrawer(
              currentId: null,
              onOpen: (_) {},
              onNew: () {},
            ),
          ),
          locale,
        );
        await tester.tap(findTooltip(l10n.moreActionsNamed('Coach')));
        await tester.pumpAndSettle();
        final items = [
          find.text(l10n.workshopPin),
          find.text(l10n.actionRename),
        ];
        final theme = AppTheme.light();
        expect(
          panelRadius(panelOf(items.first)),
          list.panel,
          reason: 'the panel has the Language list\'s 10 px corners',
        );
        for (final item in items) {
          expect(
            inkRadius(inkOf(tester, item)),
            list.row,
            reason: 'an item lights up as the list\'s 10 px rows',
          );
          final words = styleOf(tester, item);
          expect(
            words.fontWeight,
            list.words.fontWeight,
            reason: 'regular words, as the list\'s',
          );
          expect(words.fontSize, list.words.fontSize);
          expect(words.color, list.words.color);
          expect(words.color, AppColors.ink(theme.brightness));
          expect(rectOf(tester, item).height, list.height);
        }
        expect(
          rectOf(tester, items[1]).top - rectOf(tester, items[0]).top,
          list.pitch,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('dark: the ⋮ menu keeps the raised menu surface and the '
      'app\'s ink', (tester) async {
    window(tester, const Size(390, 844));
    await seed(tester);
    const locale = Locale('en');
    final l10n = lookupAppLocalizations(locale);
    await host(
      tester,
      Scaffold(
        body: WorkshopSessionsDrawer(
          currentId: null,
          onOpen: (_) {},
          onNew: () {},
        ),
      ),
      locale,
      dark: true,
    );
    await tester.tap(findTooltip(l10n.moreActionsNamed('Coach')));
    await tester.pumpAndSettle();
    final theme = AppTheme.dark();
    final pin = find.text(l10n.workshopPin);
    expect(panelOf(pin).color, theme.colorScheme.surfaceContainerHigh);
    expect(panelRadius(panelOf(pin)), BorderRadius.circular(AppRadius.sm));
    expect(styleOf(tester, pin).color, AppColors.ink(Brightness.dark));
  });
}
