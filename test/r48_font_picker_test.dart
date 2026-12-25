import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/widgets/youdao_result_card.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/fonts/fontconfig_families.dart';
import 'package:buddy/services/fonts/system_fonts.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/settings/ui_font_provider.dart';
import 'package:buddy/services/settings/ui_language_provider.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/settings_picker_row.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';

/// Owner request 2026-11-14 item 4, as redesigned the same day: one font
/// picker in Settings → General, listing the fonts that can draw the app's
/// language; a language switch the chosen font can't draw sets it back to
/// System default, with one notice.
void main() {
  // A fake device, unsorted: Latin-only fonts, fonts with both, and one with
  // Chinese letters only.
  const fonts = [
    SystemFont('Noto Serif'),
    SystemFont('AR PL UMing CN', hasChinese: true),
    SystemFont('DejaVu Sans'),
    SystemFont('Kaiti Only', hasLatin: false, hasChinese: true),
    SystemFont('Noto Sans CJK SC', hasChinese: true),
  ];
  final sorted = SystemFonts.tidy(fonts);

  setUpAll(() => loadRealFonts(materialIcons: true));

  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  ProviderContainer container({List<SystemFont>? installed}) {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        systemFontsProvider.overrideWith((ref) async => installed ?? sorted),
      ],
    );
    addTearDown(c.dispose);
    // As the app does: the system's language is English unless a test says.
    c.read(systemLocalesProvider.notifier).update(const [Locale('en')]);
    return c;
  }

  /// General under an app that follows App language and the chosen font, and
  /// watches the font's language guard, as lib/app/app.dart does.
  Future<void> pumpGeneral(
    WidgetTester tester,
    ProviderContainer c, {
    Size size = const Size(900, 2000),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: Consumer(
          builder: (context, ref, _) {
            ref.watch(fontLanguageGuardProvider);
            return MaterialApp(
              locale: ref.watch(appLocalizationsProvider).localeName == 'zh'
                  ? const Locale('zh')
                  : const Locale('en'),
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
  }

  Future<void> setLanguage(WidgetTester tester, UiLanguage language) async {
    tester
        .widget<SettingsPickerRow<UiLanguage>>(
          find.byType(SettingsPickerRow<UiLanguage>),
        )
        .onChanged(language);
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

  Future<void> pick(WidgetTester tester, String family) async {
    await tester.tap(find.byKey(ValueKey('font-row:$family')));
    await tester.pumpAndSettle();
  }

  Text rowText(WidgetTester tester, String key) => tester.widget<Text>(
    find
        .descendant(
          of: find.byKey(ValueKey('font-row:$key')),
          matching: find.byType(Text),
        )
        .first,
  );

  List<String> rowKeys(WidgetTester tester) => [
    for (final s in tester.widgetList<Semantics>(find.byType(Semantics)))
      if (s.key case ValueKey<String>(
        :final value,
      ) when value.startsWith('font-row:'))
        value.substring('font-row:'.length),
  ];

  bool ticked(WidgetTester tester, String key) => find
      .descendant(
        of: find.byKey(ValueKey('font-row:$key')),
        matching: find.byIcon(AppIcons.statusCheck),
      )
      .evaluate()
      .isNotEmpty;

  Future<String?> stored(String key) => SettingsRepo(db).getString(key);

  List<AppNotification> notices(ProviderContainer c) =>
      c.read(notificationServiceProvider);

  group('listing', () {
    test('one entry per family, A→Z, Latin or Chinese if any entry is, '
        'without hidden, vertical, emoji, symbol and icon fonts', () {
      final tidy = SystemFonts.tidy(const [
        SystemFont('noto Serif'),
        SystemFont('Noto Sans CJK SC', hasLatin: false),
        SystemFont('Noto Sans CJK SC', hasLatin: false, hasChinese: true),
        SystemFont('Noto Sans CJK SC'),
        SystemFont('.SF NS'),
        SystemFont('@MS Gothic', hasChinese: true),
        SystemFont('Noto Color Emoji'),
        SystemFont('Segoe UI Symbol'),
        SystemFont('Material Icons'),
        SystemFont('Wingdings'),
        SystemFont('  '),
        SystemFont('Arial'),
      ]);
      expect(tidy, const [
        SystemFont('Arial'),
        SystemFont('Noto Sans CJK SC', hasChinese: true),
        SystemFont('noto Serif'),
      ]);
    });

    test('a font supports English with Latin letters and Chinese with '
        'Chinese letters', () {
      const kaiti = SystemFont('Kaiti Only', hasLatin: false, hasChinese: true);
      const serif = SystemFont('Noto Serif');
      expect([kaiti.supports('en'), kaiti.supports('zh')], [false, true]);
      expect([serif.supports('en'), serif.supports('zh')], [true, false]);
    });

    test('Linux: fontconfig through its C library lists the families fc-list '
        'does, Latin as `fc-list :lang=en` and Chinese as `:lang=zh`', () {
      // Under flutter test, fontconfig reads the tester's own fonts.conf
      // (FONTCONFIG_FILE), and so does fc-list run from here; the count
      // against this machine's fonts is a `dart run` of the same code
      // (local://r48-font-picker.md).
      final raw = fontconfigFamilies();
      expect(raw, isNotEmpty);
      Set<String> fcList(String pattern) {
        final out = Process.runSync('fc-list', [pattern, 'family']);
        return {
          for (final line in (out.stdout as String).split('\n'))
            for (final name in line.split(','))
              if (name.trim().isNotEmpty) name.trim(),
        };
      }

      final all = fcList(':scalable=true');
      final en = fcList(':scalable=true:lang=en');
      final zh = fcList(':scalable=true:lang=zh');
      for (final f in raw) {
        expect(all, contains(f.family));
        expect(en.contains(f.family), f.hasLatin, reason: f.family);
        expect(zh.contains(f.family), f.hasChinese, reason: f.family);
      }
    }, skip: Platform.isLinux ? false : 'Linux only');
  });

  group('the setting', () {
    test('persists under ui.font, which backups carry, and clears to the '
        'system font', () async {
      final c = container();
      await c.read(uiFontFamilyProvider.notifier).set('Noto Serif');
      expect(await stored('ui.font'), 'Noto Serif');
      expect(SettingsRepo.isBackedUp(UiFontFamilyNotifier.key), isTrue);

      final next = container();
      await next.read(uiFontFamilyProvider.notifier).load();
      await next.read(systemFontsProvider.future);
      expect(next.read(appFontProvider), const AppFont(family: 'Noto Serif'));

      await next.read(uiFontFamilyProvider.notifier).set(null);
      expect(await stored('ui.font'), isNull);
      expect(next.read(appFontProvider).family, isNull);
    });

    test('the retired font for Chinese is cleared on load and never backed '
        'up', () async {
      await SettingsRepo(db).setString('ui.chineseFont', 'AR PL UMing CN');
      expect(SettingsRepo.isBackedUp('ui.chineseFont'), isFalse);
      final c = container();
      await c.read(uiFontFamilyProvider.notifier).load();
      expect(await stored('ui.chineseFont'), isNull);
    });

    test('a font this device lacks (a backup from another one) falls back to '
        'the system font and is kept', () async {
      await SettingsRepo(db).setString('ui.font', 'Helvetica Neue');
      final c = container();
      await c.read(uiFontFamilyProvider.notifier).load();
      await c.read(systemFontsProvider.future);
      expect(c.read(uiFontStateProvider).familyMissing, isTrue);
      expect(c.read(appFontProvider), AppFont.system);
      expect(await stored('ui.font'), 'Helvetica Neue');
    });
  });

  group('the theme', () {
    test('draws every text role in the chosen family, the system CJK list '
        'after it, so Chinese in an English UI still shows', () {
      const font = AppFont(family: 'Noto Serif');
      for (final theme in [
        AppTheme.light(font: font),
        AppTheme.dark(font: font),
      ]) {
        final roles = theme.textTheme;
        for (final style in [
          roles.displayLarge,
          roles.headlineSmall,
          roles.titleMedium,
          roles.bodyLarge,
          roles.bodyMedium,
          roles.bodySmall,
          roles.labelLarge,
          roles.labelSmall,
        ]) {
          expect(style?.fontFamily, 'Noto Serif');
          expect(style?.fontFamilyFallback, AppTypography.cjkFallback);
        }
        expect(theme.primaryTextTheme.bodyMedium?.fontFamily, 'Noto Serif');
      }
      // No font chosen: the platform's family, the CJK list as before.
      final system = AppTheme.light().textTheme.bodyMedium!;
      expect(system.fontFamily, isNot('Noto Serif'));
      expect(system.fontFamilyFallback, AppTypography.cjkFallback);
    });

    // Owner, 2026-11-23 (A): on Linux, where Roboto is rarely installed,
    // the Chinese font drew English with full-width ’ “ ”.
    test('on Linux the desktop\'s Latin fonts come before the Chinese ones; '
        'elsewhere the Chinese ones alone', () {
      for (final platform in TargetPlatform.values) {
        debugDefaultTargetPlatformOverride = platform;
        try {
          final linux = platform == TargetPlatform.linux;
          final expected = [
            if (linux) ...AppTypography.linuxLatinFallback,
            ...AppTypography.cjkFallback,
          ];
          for (final font in [
            AppFont.system,
            const AppFont(family: 'Noto Serif'),
          ]) {
            expect(
              AppTheme.light(
                font: font,
              ).textTheme.bodyMedium?.fontFamilyFallback,
              expected,
              reason: '$platform ${font.family}',
            );
          }
          if (linux) {
            expect(AppTypography.linuxLatinFallback.first, 'Noto Sans');
          }
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      }
    });

    testWidgets('AppTypography roles take the theme\'s font and fallback', (
      tester,
    ) async {
      const font = AppFont(family: 'Noto Serif');
      late TextStyle body;
      late TextStyle micro;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(font: font),
          home: Builder(
            builder: (context) {
              body = AppTypography.body(context);
              micro = AppTypography.micro(context);
              return const SizedBox();
            },
          ),
        ),
      );
      for (final style in [body, micro]) {
        expect(style.fontFamily, 'Noto Serif');
        expect(style.fontFamilyFallback, AppTypography.cjkFallback);
      }
    });
  });

  group('the picker', () {
    testWidgets('English UI: System default first, then the fonts with Latin '
        'letters A→Z, each name in its own font, the current one ticked; '
        'search by name; one Font row only', (tester) async {
      final c = container();
      await c.read(uiFontFamilyProvider.notifier).set('Noto Serif');
      await pumpGeneral(tester, c);
      // The row names the font in itself; there is no other font row.
      final row = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const ValueKey('font-setting')),
          matching: find.text('Noto Serif'),
        ),
      );
      expect(row.style?.fontFamily, 'Noto Serif');
      expect(find.byKey(const ValueKey('font-setting-chinese')), findsNothing);
      await openFontPicker(tester);
      expect(find.text('Font'), findsWidgets);
      expect(rowKeys(tester), [
        'system',
        'AR PL UMing CN',
        'DejaVu Sans',
        'Noto Sans CJK SC',
        'Noto Serif',
      ]);
      expect(rowText(tester, 'system').data, 'System default');
      for (final f in sorted.where((f) => f.hasLatin)) {
        expect(rowText(tester, f.family).style?.fontFamily, f.family);
      }
      expect(ticked(tester, 'Noto Serif'), isTrue);
      expect(ticked(tester, 'system'), isFalse);
      expect(find.text('中文'), findsNothing);

      await tester.enterText(find.byType(TextField), 'noto');
      await tester.pumpAndSettle();
      expect(rowKeys(tester), ['Noto Sans CJK SC', 'Noto Serif']);
      await tester.enterText(find.byType(TextField), 'system');
      await tester.pumpAndSettle();
      expect(rowKeys(tester), ['system']);
      await tester.enterText(find.byType(TextField), 'kaiti');
      await tester.pumpAndSettle();
      expect(find.text('No matching fonts'), findsOneWidget);
    });

    testWidgets('Chinese UI: System default first, then only the fonts with '
        'Chinese letters, A→Z', (tester) async {
      final c = container();
      await c.read(uiLanguageProvider.notifier).set(UiLanguage.zh);
      await pumpGeneral(tester, c, size: const Size(390, 844));
      await openFontPicker(tester);
      expect(rowKeys(tester), [
        'system',
        'AR PL UMing CN',
        'Kaiti Only',
        'Noto Sans CJK SC',
      ]);
      expect(rowText(tester, 'system').data, '系统默认');
      expect(rowText(tester, 'Kaiti Only').style?.fontFamily, 'Kaiti Only');
      expect(ticked(tester, 'system'), isTrue);
      // The tick ends 16 px from the row's end.
      final tick = tester.getRect(
        find.descendant(
          of: find.byKey(const ValueKey('font-row:system')),
          matching: find.byIcon(AppIcons.statusCheck),
        ),
      );
      final row = tester.getRect(find.byKey(const ValueKey('font-row:system')));
      expect(row.right - tick.right, AppSpacing.md);
      // No second picker after a pick.
      await pick(tester, 'Kaiti Only');
      expect(await stored('ui.font'), 'Kaiti Only');
      expect(find.text('Font'), findsNothing);
      expect(find.text('字体'), findsOneWidget);
    });

    testWidgets('Chinese UI on a device with no font that can show Chinese: '
        'a line under System default says so, until a search is typed '
        '(REG-263.18 A)', (tester) async {
      const line = '此设备没有其他可显示中文的字体。';
      final c = container(
        installed: SystemFonts.tidy(const [
          SystemFont('Roboto'),
          SystemFont('Noto Serif'),
        ]),
      );
      await c.read(uiLanguageProvider.notifier).set(UiLanguage.zh);
      await pumpGeneral(tester, c, size: const Size(390, 844));
      await openFontPicker(tester);
      expect(rowKeys(tester), ['system']);
      expect(find.text(line), findsOneWidget);
      final text = tester.widget<Text>(find.text(line));
      final theme = Theme.of(tester.element(find.text(line)));
      expect(text.style?.color, theme.colorScheme.onSurfaceVariant);
      expect(text.style?.fontSize, theme.textTheme.bodyMedium?.fontSize);
      // 16 px in from the sheet's start, 16 px under System default.
      final system = tester.getRect(
        find.byKey(const ValueKey('font-row:system')),
      );
      final lineRect = tester.getRect(find.text(line));
      expect(lineRect.left - system.left, AppSpacing.md);
      expect(lineRect.top - system.bottom, AppSpacing.md);
      await tester.enterText(find.byType(TextField), '系统');
      await tester.pumpAndSettle();
      expect(find.text(line), findsNothing);
    });

    testWidgets('Chinese UI with a font that can show Chinese: no line '
        '(REG-263.18 A)', (tester) async {
      final c = container();
      await c.read(uiLanguageProvider.notifier).set(UiLanguage.zh);
      await pumpGeneral(tester, c, size: const Size(390, 844));
      await openFontPicker(tester);
      expect(find.text('此设备没有其他可显示中文的字体。'), findsNothing);
    });

    testWidgets('choosing System default clears the font', (tester) async {
      final c = container();
      await c.read(uiFontFamilyProvider.notifier).set('DejaVu Sans');
      await pumpGeneral(tester, c);
      await openFontPicker(tester);
      await pick(tester, 'system');
      expect(await stored('ui.font'), isNull);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('font-setting')),
          matching: find.text('System default'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the row says when the chosen font isn\'t installed', (
      tester,
    ) async {
      await SettingsRepo(db).setString('ui.font', 'Helvetica Neue');
      final c = container();
      await pumpGeneral(tester, c);
      expect(
        find.text(
          'Helvetica Neue isn\'t installed on this device, so Buddy uses the '
          'system default.',
        ),
        findsOneWidget,
      );
      await openFontPicker(tester);
      expect(ticked(tester, 'system'), isTrue);
    });

    testWidgets('a font installed while Buddy runs is listed and applied '
        'when the picker opens, or when Buddy returns to the foreground', (
      tester,
    ) async {
      await SettingsRepo(db).setString('ui.font', 'Noto Serif');
      var installed = const [SystemFont('DejaVu Sans')];
      var listings = 0;
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          systemFontsProvider.overrideWith((ref) async {
            listings++;
            return installed;
          }),
        ],
      );
      addTearDown(c.dispose);
      c.read(systemLocalesProvider.notifier).update(const [Locale('en')]);
      await c.read(uiFontFamilyProvider.notifier).load();
      await pumpGeneral(tester, c);
      expect(c.read(uiFontStateProvider).familyMissing, isTrue);
      expect(listings, 1);

      // Installed in the background; Buddy comes back.
      installed = const [SystemFont('DejaVu Sans'), SystemFont('Noto Serif')];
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
      expect(listings, 2);
      expect(c.read(uiFontStateProvider).familyMissing, isFalse);
      expect(c.read(appFontProvider).family, 'Noto Serif');
      // With nothing missing, returning doesn't list again.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(listings, 2);

      // Opening the picker lists again: a font installed since shows.
      installed = [...installed, const SystemFont('Ubuntu')];
      await openFontPicker(tester);
      expect(listings, 3);
      expect(rowKeys(tester), contains('Ubuntu'));
    });
  });

  group('a language switch', () {
    testWidgets('en → zh with a font without Chinese letters sets System '
        'default back and says so once, in Chinese, opening General', (
      tester,
    ) async {
      final c = container();
      await c.read(uiFontFamilyProvider.notifier).set('Noto Serif');
      await pumpGeneral(tester, c);
      await setLanguage(tester, UiLanguage.zh);
      expect(await stored('ui.font'), isNull);
      expect(c.read(appFontProvider), AppFont.system);
      final saved = notices(c);
      expect(saved, hasLength(1));
      // The centre names where to pick another; the toast says it short
      // (REG-263.22 B).
      expect(
        saved.single.message,
        'Noto Serif 无法显示中文，已改用系统默认字体。如需另选，请前往“设置 → 通用”。',
      );
      expect(saved.single.summary, 'Noto Serif 无法显示中文，已改用系统字体。');
      expect(saved.single.level, NotificationLevel.warning);
      expect(saved.single.action, NotificationAction.generalSettings);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('font-setting')),
          matching: find.text('系统默认'),
        ),
        findsOneWidget,
      );
      // Back to English: the system font draws it, nothing more to say.
      await setLanguage(tester, UiLanguage.en);
      expect(notices(c), hasLength(1));
    });

    testWidgets('zh → en with a font without Latin letters sets System '
        'default back and says so in English', (tester) async {
      final c = container();
      await c.read(uiLanguageProvider.notifier).set(UiLanguage.zh);
      await c.read(uiFontFamilyProvider.notifier).set('Kaiti Only');
      await pumpGeneral(tester, c);
      await setLanguage(tester, UiLanguage.en);
      expect(await stored('ui.font'), isNull);
      expect(
        notices(c).single.message,
        'Kaiti Only can\'t show English, so Buddy switched to the system '
        'default font. To pick another, open Settings → General.',
      );
      expect(
        notices(c).single.summary,
        'Kaiti Only can\'t show English; Buddy uses the system font.',
      );
    });

    testWidgets('a font that draws both languages is kept, with no notice, '
        'both ways', (tester) async {
      final c = container();
      await c.read(uiFontFamilyProvider.notifier).set('AR PL UMing CN');
      await pumpGeneral(tester, c);
      await setLanguage(tester, UiLanguage.zh);
      await setLanguage(tester, UiLanguage.en);
      expect(await stored('ui.font'), 'AR PL UMing CN');
      expect(notices(c), isEmpty);
    });

    testWidgets('System default resolving to Chinese counts as a switch to '
        'Chinese, from the row or the system\'s own change', (tester) async {
      final c = container();
      await c.read(uiLanguageProvider.notifier).set(UiLanguage.en);
      await c.read(uiFontFamilyProvider.notifier).set('Noto Serif');
      c.read(systemLocalesProvider.notifier).update(const [Locale('zh')]);
      await pumpGeneral(tester, c);
      await setLanguage(tester, UiLanguage.system);
      expect(await stored('ui.font'), isNull);
      expect(notices(c), hasLength(1));

      // Following the system, which changes to English and back to Chinese.
      await c.read(uiFontFamilyProvider.notifier).set('DejaVu Sans');
      c.read(systemLocalesProvider.notifier).update(const [Locale('en')]);
      await tester.pumpAndSettle();
      expect(await stored('ui.font'), 'DejaVu Sans');
      c.read(systemLocalesProvider.notifier).update(const [Locale('zh')]);
      await tester.pumpAndSettle();
      expect(await stored('ui.font'), isNull);
      expect(notices(c), hasLength(2));
      expect(notices(c).first.message, startsWith('DejaVu Sans 无法显示中文'));
    });

    testWidgets('a font this device lacks is kept on a switch, with no '
        'notice', (tester) async {
      await SettingsRepo(db).setString('ui.font', 'Helvetica Neue');
      final c = container();
      await c.read(uiFontFamilyProvider.notifier).load();
      await pumpGeneral(tester, c);
      await setLanguage(tester, UiLanguage.zh);
      expect(await stored('ui.font'), 'Helvetica Neue');
      expect(notices(c), isEmpty);
    });
  });

  group('start-up', () {
    /// Buddy starting with App language System default, the system now in
    /// Chinese, and [font] stored: the gate loads the settings, then the app
    /// (watching the guard) builds.
    Future<ProviderContainer> startInChinese(
      WidgetTester tester,
      String font,
    ) async {
      await SettingsRepo(db).setString('ui.font', font);
      final c = container();
      c.read(systemLocalesProvider.notifier).update(const [Locale('zh')]);
      await c.read(uiLanguageProvider.notifier).load();
      await c.read(uiFontFamilyProvider.notifier).load();
      await pumpGeneral(tester, c);
      return c;
    }

    testWidgets('the system switched to Chinese while Buddy was closed: an '
        'English-only font is set back, with one notice in Chinese', (
      tester,
    ) async {
      final c = await startInChinese(tester, 'Noto Serif');
      expect(await stored('ui.font'), isNull);
      expect(c.read(appFontProvider), AppFont.system);
      expect(notices(c), hasLength(1));
      expect(
        notices(c).single.message,
        'Noto Serif 无法显示中文，已改用系统默认字体。如需另选，请前往“设置 → 通用”。',
      );
      expect(notices(c).single.action, NotificationAction.generalSettings);
    });

    testWidgets('a font that draws the start-up language is kept, with no '
        'notice', (tester) async {
      final c = await startInChinese(tester, 'AR PL UMing CN');
      expect(await stored('ui.font'), 'AR PL UMing CN');
      expect(notices(c), isEmpty);
    });

    testWidgets('a font this device lacks is kept at start-up, with no '
        'notice', (tester) async {
      final c = await startInChinese(tester, 'Helvetica Neue');
      expect(await stored('ui.font'), 'Helvetica Neue');
      expect(c.read(uiFontStateProvider).familyMissing, isTrue);
      expect(notices(c), isEmpty);
    });
  });

  group('Japanese', () {
    // A chosen font with Chinese letters, as the check's Droid Sans Fallback.
    const font = AppFont(family: 'Droid Sans Fallback');
    final japaneseFamily = AppTypography.japaneseFallback.first;

    testWidgets('a Japanese dictionary entry draws its headword and the '
        'senses and examples with kana in the Japanese fonts; the card\'s '
        'labels keep the chosen font', (tester) async {
      final c = container();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light(font: font),
            home: Scaffold(
              body: SingleChildScrollView(
                child: YoudaoResultCard(
                  entry: const YoudaoEntry(
                    word: '直す',
                    direction: DictDirection.zh2en,
                    definitions: ['v. なおす；直角を正す', 'n. 直角'],
                    examples: [ExamplePair(en: '角を直す。', zh: '把角改正。')],
                  ),
                  onPlayUrl: (_) async => true,
                  onPhrase: (_) {},
                  showEnrichment: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Every drawn run with the family it is drawn in (its own, else its
      // parent's, as the engine resolves it).
      final runs = <String, String?>{};
      void walk(InlineSpan span, String? family) {
        if (span is! TextSpan) return;
        final own = span.style?.fontFamily ?? family;
        final text = span.text;
        if (text != null && text.trim().isNotEmpty) runs[text.trim()] = own;
        for (final child in span.children ?? const <InlineSpan>[]) {
          walk(child, own);
        }
      }

      for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
        walk(rich.text, null);
      }
      // The Japanese text.
      for (final text in ['直す', 'なおす；直角を正す', '角を直す。']) {
        expect(runs[text], japaneseFamily, reason: text);
      }
      // The labels, and the senses and examples without kana.
      for (final text in [
        'Chinese',
        'Examples',
        '1.',
        '2.',
        'v.',
        'n.',
        '直角',
        '把角改正。',
      ]) {
        expect(runs[text], 'Droid Sans Fallback', reason: text);
      }
    });

    testWidgets('a Japanese run in Markdown, and the style a Japanese '
        'translation merges over the theme, name the Japanese family', (
      tester,
    ) async {
      late TextStyle merged;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(font: font),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                // translate_screen.dart's _translationStyle over SelectableText.
                merged = DefaultTextStyle.of(context).style.merge(
                  AppTypography.japanese(const TextStyle(fontSize: 14)),
                );
                return const AppMarkdown(data: 'ここは直骨角です。', fontSize: 14);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(merged.fontFamily, japaneseFamily);
      final spans = <TextStyle?>[];
      for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
        rich.text.visitChildren((span) {
          if (span is TextSpan && span.style?.locale?.languageCode == 'ja') {
            spans.add(span.style);
          }
          return true;
        });
      }
      expect(spans, isNotEmpty);
      for (final style in spans) {
        expect(style?.fontFamily, japaneseFamily);
      }
    });
  });
}
