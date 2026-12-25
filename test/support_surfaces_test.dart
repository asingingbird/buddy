import 'dart:io';

import 'package:buddy/core/log.dart';
import 'package:buddy/core/support_config.dart';
import 'package:buddy/core/support_launcher.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/about_settings_screen.dart';
import 'package:buddy/features/settings/settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/reveal_in_file_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// THE GATE: an unconfigured build must not offer a route it cannot complete.
///
/// A privacy row with no policy URL cannot open a policy. These tests pump
/// each surface configured and unconfigured, and assert the affordance is
/// absent in the second case rather than merely disabled.
void main() {
  final configured = SupportConfig(
    email: SupportEmail.tryParse('support@example.com'),
    privacyPolicy: PolicyUrl.tryParse('https://example.com/privacy'),
  );
  const unconfigured = SupportConfig();

  tearDown(() {
    supportUriLauncher = null;
    SupportConfig.debugReset();
  });

  Future<void> pumpAbout(
    WidgetTester tester,
    SupportConfig config, {
    Locale locale = const Locale('en'),
  }) async {
    SupportConfig.debugRunAs(config);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(c, const AboutSettingsScreen(), locale: locale),
    );
    await tester.pumpAndSettle();
  }

  group('About → Privacy & support', () {
    testWidgets(
      'Given a build with both endpoints, When About is opened, Then both rows '
      'are offered',
      (tester) async {
        await pumpAbout(tester, configured);
        expect(find.text('PRIVACY & SUPPORT'), findsOneWidget);
        expect(find.text('Privacy policy'), findsOneWidget);
        expect(find.text('Contact support'), findsOneWidget);
      },
    );

    testWidgets(
      'Given a build with neither endpoint, When About is opened, Then the '
      'whole section is absent — not a disabled row',
      (tester) async {
        await pumpAbout(tester, unconfigured);
        expect(find.text('PRIVACY & SUPPORT'), findsNothing);
        expect(find.text('Privacy policy'), findsNothing);
        expect(find.text('Contact support'), findsNothing);
        // The rest of About is untouched by the gate.
        expect(find.text('Version'), findsOneWidget);
      },
    );

    testWidgets(
      'Given only a policy URL, When About is opened, Then support is hidden '
      'while the policy row still shows',
      (tester) async {
        await pumpAbout(
          tester,
          SupportConfig(
            privacyPolicy: PolicyUrl.tryParse('https://example.com/privacy'),
          ),
        );
        expect(find.text('Privacy policy'), findsOneWidget);
        expect(find.text('Contact support'), findsNothing);
      },
    );

    testWidgets(
      'Given only a support email, When About is opened, Then the policy row '
      'is hidden while support still shows',
      (tester) async {
        await pumpAbout(
          tester,
          SupportConfig(email: SupportEmail.tryParse('support@example.com')),
        );
        expect(find.text('Contact support'), findsOneWidget);
        expect(find.text('Privacy policy'), findsNothing);
      },
    );

    testWidgets(
      'Given the configured policy row, When it is tapped, Then the exact '
      'https URL is what gets opened',
      (tester) async {
        Uri? opened;
        supportUriLauncher = (uri) async {
          opened = uri;
          return true;
        };
        await pumpAbout(tester, configured);
        await tester.tap(find.text('Privacy policy'));
        await tester.pumpAndSettle();
        expect(opened, Uri.parse('https://example.com/privacy'));
      },
    );

    testWidgets(
      'Given the configured support row, When it is tapped, Then an empty '
      'mailto to the desk is what gets opened',
      (tester) async {
        Uri? opened;
        supportUriLauncher = (uri) async {
          opened = uri;
          return true;
        };
        await pumpAbout(tester, configured);
        await tester.tap(find.text('Contact support'));
        await tester.pumpAndSettle();
        expect(opened?.scheme, 'mailto');
        expect(opened?.path, 'support@example.com');
        expect(
          Uri.splitQueryString(opened!.query).containsKey('body'),
          isFalse,
          reason: 'nothing about the user is pre-filled into a support mail',
        );
      },
    );

    testWidgets(
      'Given no app handles the link, When a row is tapped, Then the user is '
      'told rather than left thinking it worked',
      (tester) async {
        supportUriLauncher = (_) async => false;
        await pumpAbout(tester, configured);
        await tester.tap(find.text('Privacy policy'));
        await tester.pumpAndSettle();
        expect(find.text('No app is set up to open that.'), findsOneWidget);
      },
    );

    testWidgets('Given a zh locale, When About is opened, Then the rows are '
        'translated', (tester) async {
      await pumpAbout(tester, configured, locale: const Locale('zh'));
      expect(find.text('隐私政策'), findsOneWidget);
      expect(find.text('联系支持'), findsOneWidget);
    });

    testWidgets(
      'Given a narrow phone at a large text scale, When the configured rows '
      'render, Then neither locale overflows',
      (tester) async {
        // `cjk_layout_overflow_test` sweeps About, but only in the build these
        // tests run under — which has no support endpoints, so it never sees
        // these two rows. This is that gate for the configured build.
        for (final locale in const [Locale('en'), Locale('zh')]) {
          SupportConfig.debugRunAs(configured);
          tester.view.physicalSize = const Size(320, 1400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
              child: l10nProviderHost(
                ProviderContainer(),
                const AboutSettingsScreen(),
                locale: locale,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: 'About overflowed at 320px 1.3x in $locale',
          );
        }
      },
    );
  });

  group('About → Debug log', () {
    /// The dividers in About's Application card, between its rows.
    Finder applicationDividers() => find.descendant(
      of: find.ancestor(
        of: find.text('Version'),
        matching: find.byType(SettingsCard),
      ),
      matching: find.byType(Divider),
    );

    /// The Debug log row.
    Finder logRow() => find.ancestor(
      of: find.text('Debug log'),
      matching: find.byType(ListTile),
    );

    testWidgets('a debug build lists the log, which only debug builds '
        'write', (tester) async {
      await pumpAbout(tester, unconfigured);
      expect(find.text('Debug log'), findsOneWidget);
      // No log file in a test: logs go to the console only.
      expect(
        find.text('No log file: logs go to the console only.'),
        findsOneWidget,
      );
      expect(applicationDividers(), findsNWidgets(3));
      // Nothing to show, so the row offers nothing.
      final row = tester.widget<ListTile>(logRow());
      expect(row.onTap, isNull);
      expect(row.trailing, isNull);
      expect(
        find.ancestor(of: logRow(), matching: find.byType(Tooltip)),
        findsNothing,
      );
    });

    group('with a log file', () {
      const share = MethodChannel('dev.fluttercommunity.plus/share');
      late Directory root;
      late String log;
      late List<List<String>> ran;

      setUp(() {
        root = Directory.systemTemp.createTempSync('buddy-about-log-');
        log = p.join(root.path, 'buddy.log');
        File(log).writeAsStringSync('line\n');
        AppLog.debugFilePath = log;
        ran = [];
        revealProcessRunner = (executable, arguments) async {
          ran.add([executable, ...arguments]);
          return ProcessResult(0, 0, '', '');
        };
      });

      tearDown(() {
        AppLog.debugFilePath = null;
        revealProcessRunner = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(share, null);
        root.deleteSync(recursive: true);
      });

      testWidgets('on a desktop, tapping the row shows the log selected in '
          'the file manager', (tester) async {
        await pumpAbout(tester, unconfigured);
        expect(find.text(log), findsOneWidget);
        expect(
          find.descendant(
            of: logRow(),
            matching: find.byIcon(AppIcons.revealInFileManager),
          ),
          findsOneWidget,
        );
        expect(
          findTooltip('Show the log file in the file manager'),
          findsOneWidget,
        );

        await tester.tap(logRow());
        await tester.pumpAndSettle();

        expect(ran, hasLength(1));
        expect(ran.single.first, 'dbus-send');
        expect(ran.single, contains('array:string:${Uri.file(log)}'));
      }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

      testWidgets('when no file manager can show it, the user is told', (
        tester,
      ) async {
        revealProcessRunner = (executable, arguments) async {
          ran.add([executable, ...arguments]);
          return ProcessResult(0, 1, '', '');
        };
        await pumpAbout(tester, unconfigured);

        await tester.tap(logRow());
        await tester.pumpAndSettle();

        expect(ran.map((command) => command.first), ['dbus-send', 'xdg-open']);
        expect(
          find.text("Couldn't show the log file in a file manager."),
          findsOneWidget,
        );
      }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

      testWidgets('a log file deleted since is reported, and nothing runs', (
        tester,
      ) async {
        await pumpAbout(tester, unconfigured);
        File(log).deleteSync();

        await tester.tap(logRow());
        await tester.pumpAndSettle();

        expect(ran, isEmpty);
        expect(find.text('The log file no longer exists.'), findsOneWidget);
      }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

      testWidgets('on a phone, tapping the row shares the log file', (
        tester,
      ) async {
        MethodCall? shared;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(share, (call) async {
              shared = call;
              return 'com.example.files';
            });
        await pumpAbout(tester, unconfigured);
        expect(findTooltip('Share the log file'), findsOneWidget);
        expect(
          find.descendant(of: logRow(), matching: find.byIcon(AppIcons.share)),
          findsOneWidget,
        );

        await tester.tap(logRow());
        await tester.pumpAndSettle();

        final arguments = shared!.arguments as Map<Object?, Object?>;
        expect(arguments['paths'], [log]);
        expect(arguments['mimeTypes'], ['text/plain']);
        expect(ran, isEmpty);
      }, variant: TargetPlatformVariant.only(TargetPlatform.android));

      testWidgets('on a phone, a share sheet that fails to open is '
          'reported', (tester) async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(share, (call) async {
              throw PlatformException(code: 'error');
            });
        await pumpAbout(tester, unconfigured);

        await tester.tap(logRow());
        await tester.pumpAndSettle();

        expect(find.text("Couldn't share the log file."), findsOneWidget);
      }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

      testWidgets('the action is named in Chinese too', (tester) async {
        await pumpAbout(tester, unconfigured, locale: const Locale('zh'));
        expect(findTooltip('在文件管理器中显示日志文件'), findsOneWidget);
      }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
    });

    testWidgets('a release build writes no log, so lists none, and no '
        'divider is left under Open-source licenses', (tester) async {
      AppLog.debugSimulateRelease = true;
      addTearDown(AppLog.debugResetReleaseSimulation);
      await pumpAbout(tester, unconfigured);
      expect(find.text('Debug log'), findsNothing);
      expect(find.text('Open-source licenses'), findsOneWidget);
      expect(applicationDividers(), findsNWidgets(2));
    });

    // SET-47 line 2 (owner, 2026-11-24, A): the banner over About names no
    // build; a release user has no debug build and sees no log row.
    for (final (locale, debugWord) in [
      (const Locale('en'), 'debug'),
      (const Locale('zh'), '调试'),
    ]) {
      testWidgets('a release build names no debug build anywhere on About '
          '(${locale.languageCode})', (tester) async {
        AppLog.debugSimulateRelease = true;
        addTearDown(AppLog.debugResetReleaseSimulation);
        await pumpAbout(tester, configured, locale: locale);
        final texts = [
          for (final w in tester.widgetList<Text>(find.byType(Text)))
            w.data ?? w.textSpan?.toPlainText() ?? '',
        ];
        expect(texts, isNotEmpty);
        expect(
          texts.where((t) => t.toLowerCase().contains(debugWord)),
          isEmpty,
        );
      });
    }

    // SET-51.3 (owner, 2026-11-27, B): the banner says what About's row on
    // Settings says (its subtitle), as a sentence, so the two agree.
    for (final (locale, banner) in [
      (const Locale('en'), 'Version, updates, help and privacy.'),
      (const Locale('zh'), '版本、更新、帮助与隐私。'),
    ]) {
      testWidgets('the banner says the row\'s own words '
          '(${locale.languageCode})', (tester) async {
        await pumpAbout(tester, configured, locale: locale);
        final shown = tester.widget<SettingsInfoBanner>(
          find.byType(SettingsInfoBanner),
        );
        expect(shown.text, banner);
        final l10n = lookupAppLocalizations(locale);
        expect(banner, startsWith(l10n.settingsAboutSubtitle));
      });
    }
  });

  // Help & user guide is About's, under Help, and only About's: the same row
  // on Settings' main list was a duplicate (owner, 2026-11-30).
  group('Help & user guide, in About only', () {
    const guide = 'https://example.com/docs/';
    const privacy = 'https://example.com/privacy';

    Future<void> pumpSettings(
      WidgetTester tester,
      SupportConfig config, {
      Locale locale = const Locale('en'),
    }) async {
      SupportConfig.debugRunAs(config);
      tester.view.physicalSize = const Size(900, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        l10nProviderHost(container, const SettingsScreen(), locale: locale),
      );
      await tester.pumpAndSettle();
    }

    /// The box of the row titled [title]: the ink that takes its tap.
    Rect rowOf(WidgetTester tester, String title) => tester.getRect(
      find.ancestor(
        of: find.text(title),
        matching: find.byWidgetPredicate(
          (w) => w is InkWell && w.onTap != null,
        ),
      ),
    );

    test('a guide URL that is not https is refused at build time', () {
      expect(PolicyUrl.tryParse('http://example.com/docs/'), isNull);
      expect(PolicyUrl.tryParse('javascript:alert(1)'), isNull);
    });

    // SET-51.11: one address each, whatever the app's language; the
    // website's own language menu switches its pages (owner, 2026-11-27:
    // "can we just use HELP_URL and PRIVACY_POLICY_URL and add a zh/en
    // language toggle?").
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('${locale.languageCode}: a build with a guide lists no Help '
          'row on Settings\' main list, About straight under Backup & '
          'restore, and About\'s Help and Privacy policy open the build\'s '
          'one address each', (tester) async {
        final l10n = lookupAppLocalizations(locale);
        final opened = <Uri>[];
        supportUriLauncher = (uri) async {
          opened.add(uri);
          return true;
        };
        final config = SupportConfig(
          helpCenter: PolicyUrl.tryParse(guide),
          privacyPolicy: PolicyUrl.tryParse(privacy),
        );

        await pumpSettings(tester, config, locale: locale);
        expect(find.text(l10n.settingsHelp), findsNothing);
        expect(find.text(l10n.settingsHelpSubtitle), findsNothing);
        expect(find.byIcon(AppIcons.help), findsNothing);
        // Every row of the main list opens a page of Settings; none leaves
        // for the browser.
        expect(find.byIcon(AppIcons.externalLink), findsNothing);
        // The rows either side of where it stood meet with no gap, About
        // the list's last row.
        final backup = rowOf(tester, l10n.settingsBackup);
        final about = rowOf(tester, l10n.settingsAbout);
        expect(about.top, backup.bottom);
        expect(about.height, greaterThanOrEqualTo(72));
        final last = tester.widget<ListTile>(find.byType(ListTile).last);
        expect((last.title! as Text).data, l10n.settingsAbout);

        await pumpAbout(tester, config, locale: locale);
        expect(find.text(l10n.aboutHelpSection.toUpperCase()), findsOneWidget);
        expect(find.text(l10n.settingsHelp), findsOneWidget);
        await tester.tap(find.text(l10n.settingsHelp));
        await tester.pumpAndSettle();
        await tester.tap(find.text(l10n.aboutPrivacyPolicy));
        await tester.pumpAndSettle();
        expect(opened, [Uri.parse(guide), Uri.parse(privacy)]);
      });
    }
  });
}
