import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/fonts/system_fonts.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/settings/ui_font_provider.dart';
import 'package:buddy/services/settings/ui_language_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// REG-263 line 16: a stored font that this device lists again (reinstalled
/// while Buddy ran) gets the language check a language switch gives it, and
/// a picker open while it is relisted ticks it once it applies.
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  /// [installed] is read at every listing, so a test can change it.
  Future<ProviderContainer> start(
    WidgetTester tester, {
    required String language,
    required List<SystemFont> Function() installed,
  }) async {
    await SettingsRepo(db).setString('ui.font', 'Noto Serif');
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        systemFontsProvider.overrideWith((ref) async => installed()),
      ],
    );
    addTearDown(c.dispose);
    c.read(systemLocalesProvider.notifier).update([Locale(language)]);
    await c.read(uiLanguageProvider.notifier).load();
    await c.read(uiFontFamilyProvider.notifier).load();
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // As lib/app/app.dart: the guard watched, the theme in the chosen font.
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: Consumer(
          builder: (context, ref, _) {
            ref.watch(fontLanguageGuardProvider);
            return MaterialApp(
              locale: Locale(ref.watch(appLocalizationsProvider).localeName),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: AppTheme.light(font: ref.watch(appFontProvider)),
              home: const GeneralSettingsScreen(),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    return c;
  }

  Future<void> resume(WidgetTester tester) async {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
  }

  Future<void> openFontPicker(WidgetTester tester) async {
    final row = find.byKey(const ValueKey('font-setting'));
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(row);
    await tester.pumpAndSettle();
  }

  bool ticked(WidgetTester tester, String key) => find
      .descendant(
        of: find.byKey(ValueKey('font-row:$key')),
        matching: find.byIcon(AppIcons.statusCheck),
      )
      .evaluate()
      .isNotEmpty;

  Future<String?> stored() => SettingsRepo(db).getString('ui.font');

  List<AppNotification> notices(ProviderContainer c) =>
      c.read(notificationServiceProvider);

  const without = [SystemFont('DejaVu Sans')];
  const relisted = [SystemFont('DejaVu Sans'), SystemFont('Noto Serif')];

  testWidgets('a stored English-only font relisted on return in a Chinese UI '
      'is set back, with one notice in Chinese', (tester) async {
    var installed = without;
    final c = await start(tester, language: 'zh', installed: () => installed);
    expect(c.read(uiFontStateProvider).familyMissing, isTrue);
    expect(notices(c), isEmpty);

    installed = relisted;
    await resume(tester);
    expect(await stored(), isNull);
    expect(c.read(appFontProvider).family, isNull);
    expect(notices(c), hasLength(1));
    expect(
      notices(c).single.message,
      'Noto Serif 无法显示中文，已改用系统默认字体。如需另选，请前往“设置 → 通用”。',
    );
    expect(notices(c).single.action, NotificationAction.generalSettings);
  });

  testWidgets('a stored font that draws the language, relisted on return, '
      'is kept, with no notice', (tester) async {
    var installed = without;
    final c = await start(tester, language: 'en', installed: () => installed);
    installed = relisted;
    await resume(tester);
    expect(await stored(), 'Noto Serif');
    expect(c.read(appFontProvider).family, 'Noto Serif');
    expect(notices(c), isEmpty);
  });

  testWidgets('a stored English-only font in a Chinese UI whose first listing '
      'failed is set back, with one notice, once a listing succeeds', (
    tester,
  ) async {
    var fail = true;
    final c = await start(
      tester,
      language: 'zh',
      installed: () => fail ? throw StateError('no list') : relisted,
    );
    expect(await stored(), 'Noto Serif');
    expect(notices(c), isEmpty);

    fail = false;
    // Opening the picker lists the fonts again.
    await openFontPicker(tester);
    expect(await stored(), isNull);
    expect(c.read(appFontProvider).family, isNull);
    expect(notices(c), hasLength(1));
    expect(
      notices(c).single.message,
      'Noto Serif 无法显示中文，已改用系统默认字体。如需另选，请前往“设置 → 通用”。',
    );
    expect(ticked(tester, 'system'), isTrue);
  });

  testWidgets('a font that draws the language, its first listing failed, is '
      'kept with no notice once a listing succeeds', (tester) async {
    var fail = true;
    final c = await start(
      tester,
      language: 'en',
      installed: () => fail ? throw StateError('no list') : relisted,
    );
    fail = false;
    await openFontPicker(tester);
    expect(await stored(), 'Noto Serif');
    expect(ticked(tester, 'Noto Serif'), isTrue);
    expect(notices(c), isEmpty);
  });

  testWidgets('a picker opened while the stored font is relisted ticks it '
      'once it applies, not System default', (tester) async {
    var installed = without;
    final c = await start(tester, language: 'en', installed: () => installed);
    installed = relisted;
    // Opening the picker lists the fonts again.
    await openFontPicker(tester);
    expect(c.read(appFontProvider).family, 'Noto Serif');
    expect(ticked(tester, 'Noto Serif'), isTrue);
    expect(ticked(tester, 'system'), isFalse);
  });

  testWidgets('a pick keeps the closing picker\'s tick where it was', (
    tester,
  ) async {
    final c = await start(tester, language: 'en', installed: () => relisted);
    await openFontPicker(tester);
    expect(ticked(tester, 'Noto Serif'), isTrue);
    await tester.tap(find.byKey(const ValueKey('font-row:DejaVu Sans')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(c.read(appFontProvider).family, 'DejaVu Sans');
    expect(find.byKey(const ValueKey('font-row:DejaVu Sans')), findsOneWidget);
    expect(ticked(tester, 'Noto Serif'), isTrue);
    expect(ticked(tester, 'DejaVu Sans'), isFalse);
    await tester.pumpAndSettle();
    expect(await stored(), 'DejaVu Sans');
  });
}
