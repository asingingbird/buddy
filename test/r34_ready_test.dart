// The eleventh-review Ready lines that need no owner decision (2026-11-12):
// SET-35 line 3 (Add key's controller disposed), TOOLS-39 line 4 (Weather's
// search field takes the theme's outline) and XC-52 line 3 (the Workshop's
// session rows' ⋮ names its session).
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

void main() {
  late AppDatabase db;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  group("SET-35.3: Add key's text controller is disposed", () {
    for (final add in const [true, false]) {
      testWidgets(add ? 'after Add' : 'after Cancel', (tester) async {
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
          ],
        );
        addTearDown(c.dispose);
        tester.view.physicalSize = const Size(1000, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(c, const WebSearchSettingsScreen()),
        );
        await tester.pumpAndSettle();
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        await tester.tap(find.text(l10n.webSearchApiKeys).first);
        await tester.pumpAndSettle();

        // Every text controller made while the dialog is up, and whether it
        // was disposed by the time the dialog has gone.
        final made = <Object>{};
        final disposed = <Object>{};
        void track(ObjectEvent event) {
          if (event.object is! TextEditingController) return;
          if (event is ObjectCreated) made.add(event.object);
          if (event is ObjectDisposed) disposed.add(event.object);
        }

        FlutterMemoryAllocations.instance.addListener(track);
        addTearDown(
          () => FlutterMemoryAllocations.instance.removeListener(track),
        );
        await tester.tap(find.text(l10n.webSearchAddKey).first);
        await tester.pumpAndSettle();
        final field = find.descendant(
          of: find.byType(FormDialog),
          matching: find.byType(TextField),
        );
        await tester.enterText(field, 'sk-new');
        // A frame between typing and the tap, as on a device: Add turns on
        // once a key is typed (SET-47 line 7).
        await tester.pump();
        await tester.tap(
          find.descendant(
            of: find.byType(FormDialog),
            matching: find.text(add ? l10n.actionAdd : l10n.actionCancel),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(FormDialog), findsNothing);
        FlutterMemoryAllocations.instance.removeListener(track);

        expect(made, isNotEmpty, reason: "the dialog's field controller");
        expect(
          made.difference(disposed),
          isEmpty,
          reason: 'each controller the dialog made is disposed',
        );
        // The dialog still adds the key (to the first card's engine), or adds
        // nothing on Cancel.
        final keys = await tester.runAsync(() async {
          final repo = c.read(searchConfigRepoProvider);
          return [
            for (final e in SearchConfigRepo.defaultEngineOrder)
              ...await repo.keysFor(e),
          ];
        });
        expect(keys, add ? ['sk-new'] : isEmpty);
      });
    }
  });

  // SET-47 line 7 (owner, 2026-11-24, A): Add stays greyed out until a key
  // is typed, as in Add provider; Enter on a blank field does nothing.
  for (final lang in ['en', 'zh']) {
    testWidgets("SET-47.7: Add key's Add waits for a key ($lang)", (
      tester,
    ) async {
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ],
      );
      addTearDown(c.dispose);
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const WebSearchSettingsScreen(),
          locale: Locale(lang),
        ),
      );
      await tester.pumpAndSettle();
      final l10n = await AppLocalizations.delegate.load(Locale(lang));
      await tester.tap(find.text(l10n.webSearchApiKeys).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.webSearchAddKey).first);
      await tester.pumpAndSettle();
      final field = find.descendant(
        of: find.byType(FormDialog),
        matching: find.byType(TextField),
      );
      bool addEnabled() => tester
          .widget<FilledButton>(
            find.descendant(
              of: find.byType(FormDialog),
              matching: find.widgetWithText(FilledButton, l10n.actionAdd),
            ),
          )
          .enabled;

      expect(addEnabled(), isFalse, reason: 'nothing typed');
      await tester.enterText(field, '   ');
      await tester.pump();
      expect(addEnabled(), isFalse, reason: 'only spaces');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(
        find.byType(FormDialog),
        findsOneWidget,
        reason: 'Enter on a blank field leaves the dialog open',
      );

      await tester.enterText(field, ' sk-new ');
      await tester.pump();
      expect(addEnabled(), isTrue);
      await tester.tap(
        find.descendant(
          of: find.byType(FormDialog),
          matching: find.text(l10n.actionAdd),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FormDialog), findsNothing);
      final keys = await tester.runAsync(() async {
        final repo = c.read(searchConfigRepoProvider);
        return [
          for (final e in SearchConfigRepo.defaultEngineOrder)
            ...await repo.keysFor(e),
        ];
      });
      expect(keys, ['sk-new']);
    });
  }

  group("TOOLS-39.4: Weather's search field draws the theme's outline", () {
    /// Weather's city field as drawn: its decoration with the theme's
    /// defaults applied.
    InputDecoration drawn(WidgetTester tester) {
      final field = find.byType(TextField).first;
      expect(
        tester.widget<TextField>(field).decoration!.hintText,
        isNotNull,
        reason: 'the city search field',
      );
      return tester
          .widget<InputDecorator>(
            find.descendant(of: field, matching: find.byType(InputDecorator)),
          )
          .decoration;
    }

    Future<void> pumpWeather(WidgetTester tester, ThemeData theme) async {
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(c.dispose);
      phone(tester);
      await tester.pumpWidget(
        l10nProviderHost(c, const WeatherScreen(), theme: theme),
      );
      await tester.pumpAndSettle();
    }

    testWidgets("the app's theme: the same 8 px outline as before", (
      tester,
    ) async {
      await pumpWeather(tester, AppTheme.light());
      expect(
        drawn(tester).border,
        const OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(AppRadius.sm)),
        ),
      );
    });

    testWidgets('a theme with another outline: the field follows it', (
      tester,
    ) async {
      final app = AppTheme.light();
      const outline = OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(20)),
      );
      await pumpWeather(
        tester,
        app.copyWith(
          inputDecorationTheme: app.inputDecorationTheme.copyWith(
            border: outline,
          ),
        ),
      );
      expect(drawn(tester).border, outline);
    });
  });

  group("XC-52.3: the Workshop's session rows' ⋮ names its session", () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets(locale.languageCode, (tester) async {
        final semantics = tester.ensureSemantics();
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(c.dispose);
        await tester.runAsync(() async {
          for (final (id, title, at) in const [
            ('trip', 'Trip planner', 2),
            ('untitled', '', 1),
          ]) {
            await c
                .read(sessionRepoProvider)
                .upsertSession(
                  SessionRow(
                    id: id,
                    kind: SessionKind.workshop,
                    title: title,
                    createdAt: 1,
                    updatedAt: at,
                  ),
                );
          }
        });
        phone(tester);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            Scaffold(
              body: WorkshopSessionsDrawer(
                currentId: null,
                onOpen: (_) {},
                onNew: () {},
              ),
            ),
            locale: locale,
          ),
        );
        await tester.pumpAndSettle();
        final l10n = lookupAppLocalizations(locale);
        final material = MaterialLocalizations.of(
          tester.element(find.byType(WorkshopSessionsDrawer)),
        );
        for (final shown in ['Trip planner', l10n.workshopNewSessionTitle]) {
          // REG-284.10's shared History row is InkWell, not ListTile.
          final row = find.ancestor(
            of: find.text(shown),
            matching: find.byType(InkWell),
          );
          // What a screen reader reads on that row's ⋮.
          final menu = find.descendant(
            of: row,
            matching: findTooltip(l10n.moreActionsNamed(shown)),
          );
          expect(menu, findsOneWidget, reason: shown);
          expect(
            tester.getSemantics(menu),
            isSemantics(
              tooltip: l10n.moreActionsNamed(shown),
              isButton: true,
              hasTapAction: true,
            ),
            reason: shown,
          );
        }
        expect(findTooltip(material.showMenuTooltip), findsNothing);
        // The menu still opens from its named button.
        await tester.tap(findTooltip(l10n.moreActionsNamed('Trip planner')));
        await tester.pumpAndSettle();
        expect(find.text(l10n.actionDelete), findsOneWidget);
        semantics.dispose();
      });
    }
  });
}
