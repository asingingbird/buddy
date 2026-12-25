import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;

import 'package:buddy/core/apk_abi.dart';
import 'package:buddy/core/semver.dart';
import 'package:buddy/core/support_config.dart';
import 'package:buddy/core/support_launcher.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/about_settings_screen.dart';
import 'package:buddy/features/settings/settings_screen.dart';
import 'package:buddy/features/settings/update_check_controller.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/features/settings/widgets/update_check_row.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/update/device_abis.dart';
import 'package:buddy/services/update/update_checker.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/min_row_height.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Answers Check for updates' request as a test says, holding it until
/// [release] when [hold] is set, and counts the requests.
class _Server implements HttpClientAdapter {
  _Server(this.status, this.body);

  /// The connection fails with [error].
  _Server.failing(this.error) : status = 0, body = '';

  final int status;
  final String body;
  DioException Function(RequestOptions options)? error;
  bool hold = false;
  final _held = <Completer<void>>[];
  final requests = <Uri>[];

  /// The requests the client cancelled.
  int cancelled = 0;

  /// Lets held requests, and any not yet arrived, through.
  void release() {
    hold = false;
    for (final c in _held) {
      c.complete();
    }
    _held.clear();
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.uri);
    unawaited(cancelFuture?.then((_) => cancelled++));
    if (hold) {
      final gate = Completer<void>();
      _held.add(gate);
      await gate.future;
    }
    if (error case final error?) throw error(options);
    return ResponseBody.fromString(
      body,
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// A checker that answers [answer] whatever happens to its request: as a
/// source that ignores the cancel would.
class _HeldChecker extends UpdateChecker {
  _HeldChecker(this.answer);

  final Future<UpdateCheckResult> answer;

  @override
  Future<UpdateCheckResult> check(DistChannel channel, {CancelToken? cancel}) =>
      answer;
}

const _download =
    'https://github.com/asingingbird/buddy/releases/download/v1.2.0';
const _notes = 'https://github.com/asingingbird/buddy/releases/tag/v1.2.0';

/// The website's latest.json for [version].
String _latest(String version) => jsonEncode({
  'version': version,
  'notes': _notes,
  'downloads': {
    'apk': {for (final abi in apkAbis) abi: '$_download/app-$abi-release.apk'},
    'dmg': '$_download/Buddy.dmg',
    'windows': '$_download/Buddy-setup.exe',
    'flatpak': '$_download/io.github.asingingbird.buddy-$version.flatpak',
    'deb': 'https://asingingbird.github.io/buddy/apt',
  },
});

String _lookup(String version) => jsonEncode({
  'resultCount': 1,
  'results': [
    {
      'version': version,
      'trackViewUrl': 'https://apps.apple.com/us/app/buddy/id1?uo=4',
    },
  ],
});

const _guide = 'https://example.test/docs/';

void main() {
  late List<Uri> launched;
  late bool Function(Uri uri) opens;

  setUp(() {
    launched = [];
    opens = (_) => true;
    supportUriLauncher = (uri) async {
      launched.add(uri);
      return opens(uri);
    };
  });

  tearDown(() {
    supportUriLauncher = null;
    SupportConfig.debugReset();
  });

  /// About in a build distributed on [channel] (none: a developer's), with
  /// [server] answering Check for updates.
  Future<ProviderContainer> pumpAbout(
    WidgetTester tester, {
    DistChannel? channel,
    _Server? server,
    PolicyUrl? help,
    MsStoreProductId? msStore,
    Locale locale = const Locale('en'),
    Size size = const Size(900, 2400),
    double textScale = 1,
    Abi abi = Abi.androidArm64,
    bool release = false,
  }) async {
    SupportConfig.debugRunAs(
      SupportConfig(
        channel: channel,
        msStoreProductId: msStore,
        helpCenter: help,
        privacyPolicy: PolicyUrl.tryParse('https://example.test/privacy'),
        email: SupportEmail.tryParse('support@example.test'),
      ),
    );
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        updateCheckerProvider.overrideWithValue(
          // An arm64 phone's .apk build, wherever the test runs, unless a
          // test runs another ABI's.
          // A release build reads the website's 404 as the error it is
          // (PLAT-44.17 B); the tests run as a debug build otherwise.
          UpdateChecker(
            adapter: server ?? _Server(404, ''),
            abi: abi,
            missingIsUpToDate: !release,
          ),
        ),
      ],
    );
    addTearDown(c.dispose);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: l10nProviderHost(c, const AboutSettingsScreen(), locale: locale),
      ),
    );
    await tester.pumpAndSettle();
    return c;
  }

  Finder row() => find.byType(UpdateCheckRow);

  /// The command box showing [command]: where it doesn't fit one line it
  /// breaks between words, a line break for a space (owner, 2026-12-01,
  /// SE-SET-57.14 C; test/update_command_wrap_test.dart).
  Finder commandText(String command) => find.byWidgetPredicate(
    (w) => w is SelectableText && w.data?.replaceAll('\n', ' ') == command,
  );

  Future<void> tapCheck(WidgetTester tester) async {
    await tester.tap(find.text('Check for updates'));
    await tester.pumpAndSettle();
  }

  group('Check for updates', () {
    testWidgets('a build that names no channel has no row', (tester) async {
      await pumpAbout(tester);
      expect(row(), findsNothing);
      expect(find.text('Check for updates'), findsNothing);
      expect(find.text('Version'), findsOneWidget);
    });

    testWidgets('with a channel the row sits under Version, says whom it '
        'asks, and asks nothing until tapped', (tester) async {
      final server = _Server(200, _latest('1.0.0'));
      await pumpAbout(tester, channel: DistChannel.apk, server: server);
      expect(row(), findsOneWidget);
      expect(
        find.text("Asks Buddy's website whether there is a newer version."),
        findsOneWidget,
      );
      final version = tester.getTopLeft(find.text('Version')).dy;
      final check = tester.getTopLeft(find.text('Check for updates')).dy;
      final licenses = tester.getTopLeft(find.text('Open-source licenses')).dy;
      expect(version, lessThan(check));
      expect(check, lessThan(licenses));
      // Opening About asks no one (PRIVACY.md: only when tapped).
      expect(server.requests, isEmpty);
      await tapCheck(tester);
      expect(server.requests, [
        Uri.parse('https://asingingbird.github.io/buddy/latest.json'),
      ]);
    });

    testWidgets('an App Store build asks only the App Store', (tester) async {
      final server = _Server(200, _lookup('1.2.0'));
      await pumpAbout(tester, channel: DistChannel.appstore, server: server);
      expect(
        find.text('Asks the App Store whether there is a newer version.'),
        findsOneWidget,
      );
      await tapCheck(tester);
      expect(server.requests.map((u) => u.host), ['itunes.apple.com']);
      expect(find.text('Version 1.2.0 is available.'), findsOneWidget);
      expect(find.text('Release notes'), findsNothing);
      await tester.tap(find.text('Open the App Store'));
      await tester.pumpAndSettle();
      expect(launched, [
        Uri.parse('https://apps.apple.com/us/app/buddy/id1?uo=4'),
      ]);
    });

    // CH-26 (owner, 2026-11-27, note: "the spinning circle should be a
    // stop button within spinning circle like what's other places").
    testWidgets('while it asks, the row says Checking… with the spinning '
        'Stop and takes no second tap; then it is up to date', (tester) async {
      final server = _Server(200, _latest('1.0.0'))..hold = true;
      await pumpAbout(tester, channel: DistChannel.dmg, server: server);
      await tester.tap(find.text('Check for updates'));
      await tester.pump();
      expect(find.text('Checking…'), findsOneWidget);
      expect(find.byType(CircleStopButton), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      // The Stop takes the spinner's place: its 24 px ring at the end of
      // the row, its 32 px highlight and a 48 px target.
      final glyph = tester.getRect(find.byType(StopGlyph));
      expect(glyph.size, const Size.square(24));
      final tile = tester.getRect(
        find.descendant(of: row(), matching: find.byType(ListTile)),
      );
      expect(tile.right - glyph.right, 16);
      expect(glyph.center.dy, closeTo(tile.center.dy, 0.5));
      expect(
        tester.getSize(
          find.descendant(
            of: find.byType(CircleStopButton),
            matching: find.byType(IconButton),
          ),
        ),
        const Size.square(48),
      );
      expect(findTooltip('Stop'), findsOneWidget);
      // The row takes the tap (SET-51.17 A): none while it checks.
      expect(
        tester
            .widget<FilledMinRow>(
              find.descendant(of: row(), matching: find.byType(FilledMinRow)),
            )
            .onTap,
        isNull,
      );
      server.release();
      await tester.pumpAndSettle();
      expect(server.requests, hasLength(1));
      expect(find.text('Checking…'), findsNothing);
      expect(find.byType(CircleStopButton), findsNothing);
      expect(find.text('Buddy is up to date.'), findsOneWidget);
    });

    test('an answer that comes after Stop is dropped', () async {
      final gate = Completer<UpdateCheckResult>();
      final c = ProviderContainer(
        overrides: [
          updateCheckerProvider.overrideWithValue(_HeldChecker(gate.future)),
        ],
      );
      addTearDown(c.dispose);
      final controller = c.read(updateCheckProvider.notifier);
      final running = controller.check(
        DistChannel.dmg,
        lookupAppLocalizations(const Locale('en')),
      );
      expect(c.read(updateCheckProvider).checking, isTrue);
      controller.stop();
      gate.complete(
        UpdateAvailable(
          version: SemVer.tryParse('1.2.0')!,
          page: Uri.parse(_notes),
        ),
      );
      await running;
      expect(c.read(updateCheckProvider).checking, isFalse);
      expect(c.read(updateCheckProvider).result, isNull);
    });

    for (final (locale, first, checking, stop) in [
      (
        const Locale('en'),
        "Asks Buddy's website whether there is a newer version.",
        'Checking…',
        'Stop',
      ),
      (const Locale('zh'), '向 Buddy 网站查询是否有新版本。', '检查中…', '停止'),
    ]) {
      testWidgets('Stop cancels the request and the row returns to its first '
          'state, saying nothing (${locale.languageCode})', (tester) async {
        final server = _Server(200, _latest('1.2.0'))..hold = true;
        final c = await pumpAbout(
          tester,
          channel: DistChannel.dmg,
          server: server,
          locale: locale,
        );
        await tester.tap(find.byType(UpdateCheckRow));
        // Until the request is with the server, waiting for its answer.
        await tester.pump(const Duration(milliseconds: 50));
        expect(server.requests, hasLength(1));
        expect(find.text(checking), findsOneWidget);
        await tester.tap(findTooltip(stop));
        await tester.pump();
        expect(server.cancelled, 1);
        expect(find.text(first), findsOneWidget);
        expect(find.text(checking), findsNothing);
        expect(find.byType(CircleStopButton), findsNothing);
        expect(c.read(updateCheckProvider).checking, isFalse);
        // The answer arriving after Stop changes nothing, and no error is
        // raised for a check the user stopped.
        server.release();
        await tester.pumpAndSettle();
        expect(find.text(first), findsOneWidget);
        expect(find.textContaining('1.2.0'), findsNothing);
        expect(find.textContaining("Couldn't check"), findsNothing);
        expect(find.textContaining('无法检查更新'), findsNothing);
        // And it can be asked again.
        await tester.tap(find.byType(UpdateCheckRow));
        await tester.pumpAndSettle();
        expect(server.requests, hasLength(2));
        expect(find.textContaining('1.2.0'), findsWidgets);
      });
    }

    testWidgets('in a debug or profile build, nothing released yet (404) '
        'reads as up to date, not an error', (tester) async {
      await pumpAbout(
        tester,
        channel: DistChannel.windows,
        server: _Server(404, 'Not Found'),
      );
      await tapCheck(tester);
      expect(find.text('Buddy is up to date.'), findsOneWidget);
      expect(find.textContaining("Couldn't check"), findsNothing);
    });

    // PLAT-44 line 17 (owner, 2026-11-30, PLAT-44.17 B): after the first
    // release, a website answering 404 for latest.json has lost the file or
    // the site, and "Buddy is up to date." would hide every new version.
    for (final (locale, error, first) in [
      (
        const Locale('en'),
        "Couldn't check for updates: The server returned an error "
            '(HTTP 404). Try again later.',
        'Check for updates',
      ),
      (const Locale('zh'), '无法检查更新：服务器返回了错误（HTTP 404）。请稍后重试。', '检查更新'),
    ]) {
      testWidgets('in a release build, a 404 shows the error notice and the '
          'row can be tapped again ($locale)', (tester) async {
        final server = _Server(404, 'Not Found');
        final c = await pumpAbout(
          tester,
          channel: DistChannel.dmg,
          server: server,
          locale: locale,
          release: true,
        );
        await tester.tap(find.text(first));
        await tester.pumpAndSettle();
        expect(find.text(error), findsOneWidget);
        expect(find.text('Buddy is up to date.'), findsNothing);
        expect(find.text('Buddy 已是最新版本。'), findsNothing);
        expect(c.read(updateCheckProvider).checking, isFalse);
        expect(c.read(updateCheckProvider).result, isNull);
        // Ready to ask again.
        await tester.tap(find.text(first));
        await tester.pumpAndSettle();
        expect(server.requests, hasLength(2));
        await tester.pump(const Duration(seconds: 10));
      });
    }

    for (final (channel, file) in [
      (DistChannel.dmg, 'Buddy.dmg'),
      (DistChannel.windows, 'Buddy-setup.exe'),
    ]) {
      testWidgets('a newer version on $channel downloads its file and shows '
          'the release notes', (tester) async {
        await pumpAbout(
          tester,
          channel: channel,
          server: _Server(200, _latest('1.2.0')),
        );
        await tapCheck(tester);
        expect(find.text('Version 1.2.0 is available.'), findsOneWidget);
        expect(find.byType(CopyButton), findsNothing);
        await tester.tap(find.text('Download version 1.2.0'));
        await tester.pumpAndSettle();
        expect(launched, [Uri.parse('$_download/$file')]);
        await tester.tap(find.text('Release notes'));
        await tester.pumpAndSettle();
        expect(launched.last, Uri.parse(_notes));
      });
    }

    // CH-10 (owner, 2026-11-27, note: "show a dialog before downloading,
    // let uer choose"): the .apk build asks which APK first.
    group('the .apk build asks which APK to download', () {
      /// The Android runner answering [abis]; null answers no list, as when
      /// Android's couldn't be read.
      void runner(List<String>? abis) => TestDefaultBinaryMessengerBinding
          .instance
          .defaultBinaryMessenger
          .setMockMethodCallHandler(deviceAbisChannel, (_) async => abis);
      tearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(deviceAbisChannel, null),
      );

      /// About in an .apk build running as [abi], its check answered with
      /// [latest] (every APK by default), and Download version tapped.
      Future<void> openChoice(
        WidgetTester tester, {
        Locale? locale,
        Abi abi = Abi.androidArm64,
        String? latest,
      }) async {
        await pumpAbout(
          tester,
          channel: DistChannel.apk,
          server: _Server(200, latest ?? _latest('1.2.0')),
          locale: locale ?? const Locale('en'),
          abi: abi,
        );
        final zh = locale?.languageCode == 'zh';
        await tester.tap(find.text(zh ? '检查更新' : 'Check for updates'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.text(zh ? '下载版本 1.2.0' : 'Download version 1.2.0'),
        );
        await tester.pumpAndSettle();
      }

      /// Whether the dialog's row showing [text] can be tapped.
      bool enabled(WidgetTester tester, String text) => tester
          .widget<ListTile>(
            find.ancestor(of: find.text(text), matching: find.byType(ListTile)),
          )
          .enabled;

      /// latest.json for 1.2.0 listing only the APKs for [abis].
      String only(List<String> abis) => jsonEncode({
        'version': '1.2.0',
        'notes': _notes,
        'downloads': {
          'apk': {
            for (final abi in abis) abi: '$_download/app-$abi-release.apk',
          },
        },
      });

      testWidgets('each APK named for a user, the best for this phone '
          'marked; the one chosen downloads', (tester) async {
        runner(['arm64-v8a', 'armeabi-v7a', 'armeabi']);
        // The 32-bit APK installed on a 64-bit phone: every row it runs can
        // replace it.
        await openChoice(tester, abi: Abi.androidArm);
        expect(launched, isEmpty);
        expect(find.byType(ApkChoiceDialog), findsOneWidget);
        expect(find.text('Choose the APK'), findsOneWidget);
        expect(
          find.text(
            'Version 1.2.0 has one APK for each kind of processor. Choose '
            'the one for this device:',
          ),
          findsOneWidget,
        );
        for (final (title, subtitle, runs) in [
          (
            '64-bit ARM (most phones)',
            'arm64-v8a · Best for this device',
            true,
          ),
          ('32-bit ARM (older phones)', 'armeabi-v7a', true),
          (
            '64-bit x86 (Chromebooks and emulators)',
            "x86_64 · Doesn't run on this device",
            false,
          ),
        ]) {
          expect(find.text(title), findsOneWidget);
          expect(find.text(subtitle), findsOneWidget);
          expect(
            tester
                .widget<ListTile>(
                  find.ancestor(
                    of: find.text(title),
                    matching: find.byType(ListTile),
                  ),
                )
                .enabled,
            runs,
            reason: title,
          );
        }
        await tester.tap(find.text('32-bit ARM (older phones)'));
        await tester.pumpAndSettle();
        expect(find.byType(ApkChoiceDialog), findsNothing);
        expect(launched, [Uri.parse('$_download/app-armeabi-v7a-release.apk')]);
      });

      testWidgets('those the phone can\'t run are grayed out', (tester) async {
        runner(['armeabi-v7a', 'armeabi']);
        await openChoice(tester, abi: Abi.androidArm);
        expect(find.text('armeabi-v7a · Best for this device'), findsOneWidget);
        for (final (title, subtitle) in [
          (
            '64-bit ARM (most phones)',
            "arm64-v8a · Doesn't run on this device",
          ),
          (
            '64-bit x86 (Chromebooks and emulators)',
            "x86_64 · Doesn't run on this device",
          ),
        ]) {
          expect(find.text(subtitle), findsOneWidget);
          expect(
            tester
                .widget<ListTile>(
                  find.ancestor(
                    of: find.text(title),
                    matching: find.byType(ListTile),
                  ),
                )
                .enabled,
            isFalse,
          );
          await tester.tap(find.text(title), warnIfMissed: false);
          await tester.pumpAndSettle();
          expect(find.byType(ApkChoiceDialog), findsOneWidget);
        }
        expect(launched, isEmpty);
      });

      testWidgets('without Android\'s list, the type this build runs as is '
          'marked and every one can be chosen', (tester) async {
        runner(null);
        // A 32-bit build, which every APK can replace.
        await openChoice(tester, abi: Abi.androidArm);
        expect(find.text('armeabi-v7a · Best for this device'), findsOneWidget);
        expect(find.text('arm64-v8a'), findsOneWidget);
        expect(find.text('x86_64'), findsOneWidget);
        await tester.tap(find.text('64-bit x86 (Chromebooks and emulators)'));
        await tester.pumpAndSettle();
        expect(launched, [Uri.parse('$_download/app-x86_64-release.apk')]);
      });

      // SET-54.14 (owner, 2026-11-28, A): Android refuses an update whose
      // versionCode is lower than the installed one's, and each split APK's
      // is its ABI's code (32-bit ARM 1, 64-bit ARM 2, 64-bit x86 4) × 1000
      // plus the build number, so a lower ABI's APK can't replace the
      // running build's.
      for (final (name, abi, abis, rows)
          in <(String, Abi, List<String>?, List<(String, bool)>)>[
            (
              'a 64-bit ARM build on a 64-bit phone',
              Abi.androidArm64,
              ['arm64-v8a', 'armeabi-v7a', 'armeabi'],
              [
                ('arm64-v8a · Best for this device', true),
                ("armeabi-v7a · Can't replace this install", false),
                ("x86_64 · Doesn't run on this device", false),
              ],
            ),
            (
              'a 64-bit ARM build without Android\'s list',
              Abi.androidArm64,
              null,
              [
                ('arm64-v8a · Best for this device', true),
                ("armeabi-v7a · Can't replace this install", false),
                ('x86_64', true),
              ],
            ),
            (
              'a 32-bit ARM build on a 64-bit phone',
              Abi.androidArm,
              ['arm64-v8a', 'armeabi-v7a', 'armeabi'],
              [
                ('arm64-v8a · Best for this device', true),
                ('armeabi-v7a', true),
                ("x86_64 · Doesn't run on this device", false),
              ],
            ),
            (
              'a 64-bit x86 build on a Chromebook that runs ARM too',
              Abi.androidX64,
              ['x86_64', 'arm64-v8a', 'armeabi-v7a'],
              [
                ('x86_64 · Best for this device', true),
                ("arm64-v8a · Can't replace this install", false),
                ("armeabi-v7a · Can't replace this install", false),
              ],
            ),
            (
              // Greyed for both reasons, a row gives the first.
              'a 64-bit x86 build on a device that runs no ARM',
              Abi.androidX64,
              ['x86_64'],
              [
                ('x86_64 · Best for this device', true),
                ("arm64-v8a · Doesn't run on this device", false),
                ("armeabi-v7a · Doesn't run on this device", false),
              ],
            ),
          ]) {
        testWidgets('$name: an APK Android won\'t install over it is grayed '
            'out and says it can\'t replace this install', (tester) async {
          runner(abis);
          await openChoice(tester, abi: abi);
          for (final (subtitle, on) in rows) {
            expect(find.text(subtitle), findsOneWidget, reason: subtitle);
            expect(enabled(tester, subtitle), on, reason: subtitle);
          }
          for (final (subtitle, on) in rows) {
            if (on) continue;
            await tester.tap(find.text(subtitle), warnIfMissed: false);
            await tester.pumpAndSettle();
          }
          expect(find.byType(ApkChoiceDialog), findsOneWidget);
          expect(launched, isEmpty);
        });
      }

      testWidgets('Cancel downloads nothing', (tester) async {
        runner(['arm64-v8a']);
        await openChoice(tester);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(find.byType(ApkChoiceDialog), findsNothing);
        expect(launched, isEmpty);
        // Release notes still opens the notes.
        await tester.tap(find.text('Release notes'));
        await tester.pumpAndSettle();
        expect(launched, [Uri.parse(_notes)]);
      });

      testWidgets('in Chinese', (tester) async {
        runner(['arm64-v8a', 'armeabi-v7a', 'armeabi']);
        await openChoice(tester, locale: const Locale('zh'));
        expect(find.text('选择 APK'), findsOneWidget);
        expect(
          find.text('版本 1.2.0 为每种处理器各提供一个 APK。请选择适用于这台设备的那个：'),
          findsOneWidget,
        );
        expect(find.text('64 位 ARM（大多数手机）'), findsOneWidget);
        expect(find.text('arm64-v8a · 最适合这台设备'), findsOneWidget);
        expect(find.text('32 位 ARM（较旧的手机）'), findsOneWidget);
        // SET-54.14 A: the 32-bit APK can't replace this 64-bit build.
        expect(find.text('armeabi-v7a · 无法替换当前安装'), findsOneWidget);
        expect(enabled(tester, 'armeabi-v7a · 无法替换当前安装'), isFalse);
        expect(find.text('64 位 x86（Chromebook 和模拟器）'), findsOneWidget);
        expect(find.text('取消'), findsOneWidget);
        runner(['armeabi-v7a']);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('下载版本 1.2.0'));
        await tester.pumpAndSettle();
        expect(find.text('arm64-v8a · 无法在这台设备上运行'), findsOneWidget);
      });

      testWidgets('a release that lists no APK opens its page at once', (
        tester,
      ) async {
        runner(['arm64-v8a']);
        await pumpAbout(
          tester,
          channel: DistChannel.apk,
          server: _Server(
            200,
            jsonEncode({
              'version': '1.2.0',
              'notes': _notes,
              'downloads': {'apk': <String, Object?>{}},
            }),
          ),
        );
        await tapCheck(tester);
        await tester.tap(find.text('Download version 1.2.0'));
        await tester.pumpAndSettle();
        expect(find.byType(ApkChoiceDialog), findsNothing);
        expect(launched, [Uri.parse(_notes)]);
      });

      // REG-315.7 (owner, 2026-11-28, A), as CH-11 A recorded: "Kept: with
      // no APK for the phone's processor, the release page opens."
      testWidgets('a release none of whose APKs runs on the phone opens its '
          'page at once', (tester) async {
        runner(['armeabi-v7a', 'armeabi']);
        await openChoice(
          tester,
          abi: Abi.androidArm,
          latest: only(['arm64-v8a', 'x86_64']),
        );
        expect(find.byType(ApkChoiceDialog), findsNothing);
        expect(launched, [Uri.parse(_notes)]);
      });

      testWidgets('without Android\'s list it asks, every APK able to run', (
        tester,
      ) async {
        runner(null);
        await openChoice(
          tester,
          abi: Abi.androidArm,
          latest: only(['arm64-v8a', 'x86_64']),
        );
        expect(find.byType(ApkChoiceDialog), findsOneWidget);
        expect(launched, isEmpty);
        expect(enabled(tester, 'arm64-v8a'), isTrue);
        expect(enabled(tester, 'x86_64'), isTrue);
      });

      testWidgets('where one runs it asks, even when Android won\'t install '
          'that one over this build', (tester) async {
        runner(['arm64-v8a', 'armeabi-v7a', 'armeabi']);
        await openChoice(tester, latest: only(['armeabi-v7a', 'x86_64']));
        expect(find.byType(ApkChoiceDialog), findsOneWidget);
        expect(launched, isEmpty);
        // Nothing here is best: the one that runs can't replace this build.
        expect(find.textContaining('Best for this device'), findsNothing);
        for (final subtitle in [
          "armeabi-v7a · Can't replace this install",
          "x86_64 · Doesn't run on this device",
        ]) {
          expect(enabled(tester, subtitle), isFalse, reason: subtitle);
        }
      });
    });

    testWidgets('the .flatpak bundle downloads the new file and shows the '
        'command that installs it', (tester) async {
      await pumpAbout(
        tester,
        channel: DistChannel.flatpak,
        server: _Server(200, _latest('1.2.0')),
      );
      await tapCheck(tester);
      expect(
        find.text('Then install it as before, in the folder you saved it to:'),
        findsOneWidget,
      );
      // The file just downloaded, by the name each release gives it
      // (SET-51.10 A).
      expect(
        commandText(
          'flatpak install --user io.github.asingingbird.buddy-1.2.0.flatpak',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Flathub'), findsNothing);
      await tester.tap(find.text('Download version 1.2.0'));
      await tester.pumpAndSettle();
      expect(launched, [
        Uri.parse('$_download/io.github.asingingbird.buddy-1.2.0.flatpak'),
      ]);
    });

    testWidgets('the .deb shows the apt command to copy and the notes, and no '
        'download', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await pumpAbout(
        tester,
        channel: DistChannel.deb,
        server: _Server(200, _latest('1.2.0')),
      );
      await tapCheck(tester);
      expect(find.text('Version 1.2.0 is available.'), findsOneWidget);
      expect(
        find.text('Update it in your software center, or run:'),
        findsOneWidget,
      );
      expect(
        commandText('sudo apt update && sudo apt install --only-upgrade buddy'),
        findsOneWidget,
      );
      expect(find.byType(OutlinedButton), findsNothing);
      expect(find.text('Release notes'), findsOneWidget);
      await tester.tap(find.byType(CopyButton));
      await tester.pump();
      expect(
        copied,
        'sudo apt update && sudo apt install --only-upgrade buddy',
      );
      await tester.pump(const Duration(seconds: 2));
    });

    for (final (channel, words, pages) in [
      (
        DistChannel.play,
        'Google Play keeps Buddy up to date.',
        [
          'market://details?id=io.github.asingingbird.buddy',
          'https://play.google.com/store/apps/details?id=io.github.asingingbird.buddy',
        ],
      ),
      (
        DistChannel.msstore,
        'The Microsoft Store keeps Buddy up to date.',
        [
          'ms-windows-store://pdp/?productid=9NBLGGH4NNS1',
          'https://apps.microsoft.com/detail/9NBLGGH4NNS1',
        ],
      ),
      (
        DistChannel.flathub,
        'Flathub keeps Buddy up to date.',
        [
          'appstream://io.github.asingingbird.buddy',
          'https://flathub.org/apps/io.github.asingingbird.buddy',
        ],
      ),
    ]) {
      testWidgets('$channel asks nothing and opens its store, its app first, '
          'and says so when nothing opens', (tester) async {
        final server = _Server(200, _latest('1.2.0'));
        await pumpAbout(
          tester,
          channel: channel,
          server: server,
          msStore: MsStoreProductId.tryParse('9NBLGGH4NNS1'),
        );
        expect(find.text(words), findsOneWidget);
        await tester.tap(find.text('Check for updates'));
        await tester.pumpAndSettle();
        expect(server.requests, isEmpty);
        expect(find.text('Checking…'), findsNothing);
        expect(launched.map((u) => '$u'), [pages.first]);

        launched.clear();
        opens = (uri) => uri.scheme == 'https';
        await tester.tap(find.text('Check for updates'));
        await tester.pumpAndSettle();
        expect(launched.map((u) => '$u'), pages);
        expect(find.text('No app is set up to open that.'), findsNothing);

        opens = (_) => false;
        await tester.tap(find.text('Check for updates'));
        await tester.pumpAndSettle();
        expect(find.text('No app is set up to open that.'), findsOneWidget);
        expect(server.requests, isEmpty);
      });
    }

    testWidgets('a Microsoft Store build without its product id has no row', (
      tester,
    ) async {
      await pumpAbout(tester, channel: DistChannel.msstore);
      expect(row(), findsNothing);
      expect(find.text('Check for updates'), findsNothing);
    });

    testWidgets('an older latest version is up to date', (tester) async {
      await pumpAbout(
        tester,
        channel: DistChannel.apk,
        server: _Server(200, _latest('0.9.0')),
      );
      await tapCheck(tester);
      expect(find.text('Buddy is up to date.'), findsOneWidget);
    });

    for (final (name, server, reason) in [
      (
        'offline',
        _Server.failing(
          (o) => DioException.connectionError(requestOptions: o, reason: 'x'),
        ),
        'Network error. Check your connection.',
      ),
      (
        'a timeout',
        _Server.failing(
          (o) => DioException.receiveTimeout(
            timeout: const Duration(seconds: 8),
            requestOptions: o,
          ),
        ),
        'Request timed out. Please try again.',
      ),
      ('a malformed answer', _Server(200, 'not json'), 'Something went wrong.'),
    ]) {
      testWidgets('$name raises the error notice and the row can be tapped '
          'again', (tester) async {
        final c = await pumpAbout(
          tester,
          channel: DistChannel.apk,
          server: server,
        );
        await tapCheck(tester);
        final message = "Couldn't check for updates: $reason";
        expect(find.text(message), findsOneWidget);
        expect(c.read(updateCheckProvider).result, isNull);
        expect(
          find.text("Asks Buddy's website whether there is a newer version."),
          findsOneWidget,
        );
        await tapCheck(tester);
        expect(server.requests, hasLength(2));
      });
    }

    // SET-51 line 12: a screen reader hears the result when a check ends,
    // in the language shown, as OCR's result is (TR-44.7 A); a failure is
    // heard through its error notice only.
    for (final locale in const [Locale('en'), Locale('zh')]) {
      for (final (latest, heard) in [
        ('1.0.0', 'up to date'),
        ('1.2.0', 'the newer version'),
      ]) {
        final newer = latest == '1.2.0';
        testWidgets('a screen reader hears $heard (${locale.languageCode})', (
          tester,
        ) async {
          final l10n = lookupAppLocalizations(locale);
          await pumpAbout(
            tester,
            channel: DistChannel.dmg,
            server: _Server(200, _latest(latest)),
            locale: locale,
          );
          tester.takeAnnouncements();
          await tester.tap(find.text(l10n.aboutCheckForUpdates));
          await tester.pumpAndSettle();
          final said = newer
              ? l10n.aboutUpdateAvailable('1.2.0')
              : l10n.aboutUpdateUpToDate;
          expect(
            [for (final a in tester.takeAnnouncements()) a.message],
            [said],
          );
          expect(find.text(said), findsOneWidget);
        });
      }
    }

    testWidgets('a failed check announces nothing beside its error notice', (
      tester,
    ) async {
      await pumpAbout(
        tester,
        channel: DistChannel.apk,
        server: _Server.failing(
          (o) => DioException.connectionError(requestOptions: o, reason: 'x'),
        ),
      );
      tester.takeAnnouncements();
      await tapCheck(tester);
      expect(
        find.text(
          "Couldn't check for updates: Network error. Check your connection.",
        ),
        findsOneWidget,
      );
      expect(tester.takeAnnouncements(), isEmpty);
    });

    testWidgets('the result stays when About is opened again', (tester) async {
      final server = _Server(200, _latest('1.2.0'));
      final c = await pumpAbout(
        tester,
        channel: DistChannel.apk,
        server: server,
      );
      await tapCheck(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(l10nProviderHost(c, const AboutSettingsScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Version 1.2.0 is available.'), findsOneWidget);
      expect(server.requests, hasLength(1));
    });

    testWidgets('in Chinese', (tester) async {
      await pumpAbout(
        tester,
        channel: DistChannel.flatpak,
        server: _Server(200, _latest('1.2.0')),
        locale: const Locale('zh'),
      );
      expect(find.text('检查更新'), findsOneWidget);
      expect(find.text('向 Buddy 网站查询是否有新版本。'), findsOneWidget);
      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();
      expect(find.text('新版本 1.2.0 已发布。'), findsOneWidget);
      expect(find.text('下载版本 1.2.0'), findsOneWidget);
      expect(find.text('更新说明'), findsOneWidget);
      expect(find.text('然后在保存它的文件夹中照常安装：'), findsOneWidget);
      expect(
        commandText(
          'flatpak install --user io.github.asingingbird.buddy-1.2.0.flatpak',
        ),
        findsOneWidget,
      );
    });

    testWidgets('a store row in Chinese', (tester) async {
      await pumpAbout(
        tester,
        channel: DistChannel.play,
        locale: const Locale('zh'),
      );
      expect(find.text('Buddy 通过 Google Play 保持最新。'), findsOneWidget);
    });

    for (final locale in const [Locale('en'), Locale('zh')]) {
      for (final channel in [
        DistChannel.flatpak,
        DistChannel.deb,
        DistChannel.windows,
        DistChannel.msstore,
      ]) {
        testWidgets('the row fits a 320 px phone at 1.3× text '
            '(${locale.languageCode}, $channel)', (tester) async {
          await pumpAbout(
            tester,
            channel: channel,
            msStore: MsStoreProductId.tryParse('9NBLGGH4NNS1'),
            server: _Server(200, _latest('1.20.10')),
            locale: locale,
            size: const Size(320, 2400),
            textScale: 1.3,
          );
          await tester.tap(find.byType(UpdateCheckRow));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          if (channel.source.asks) {
            expect(find.textContaining('1.20.10'), findsWidgets);
          }
        });
      }
    }
  });

  group('Settings → About row', () {
    for (final (locale, subtitle) in [
      (const Locale('en'), 'Version, updates, help and privacy'),
      (const Locale('zh'), '版本、更新、帮助与隐私'),
    ]) {
      testWidgets('names updates and help (${locale.languageCode})', (
        tester,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(c.dispose);
        tester.view.physicalSize = const Size(900, 2000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(c, const SettingsScreen(), locale: locale),
        );
        await tester.pumpAndSettle();
        expect(find.text(subtitle), findsOneWidget);
      });
    }
  });

  group('About → Help', () {
    testWidgets('a build with a guide lists Help under Application, above '
        'Privacy & support, and opens the guide', (tester) async {
      await pumpAbout(
        tester,
        channel: DistChannel.apk,
        help: PolicyUrl.tryParse(_guide),
      );
      expect(find.text('HELP'), findsOneWidget);
      expect(find.text('Help & user guide'), findsOneWidget);
      expect(
        find.text('How to install, set up and use each tool'),
        findsOneWidget,
      );
      double top(String text) => tester.getTopLeft(find.text(text)).dy;
      expect(top('APPLICATION'), lessThan(top('HELP')));
      expect(top('HELP'), lessThan(top('PRIVACY & SUPPORT')));
      expect(top('PRIVACY & SUPPORT'), lessThan(top('YOUR DATA')));

      await tester.tap(find.text('Help & user guide'));
      await tester.pumpAndSettle();
      expect(launched, [Uri.parse(_guide)]);
    });

    testWidgets('no app to open the guide says so', (tester) async {
      opens = (_) => false;
      await pumpAbout(tester, help: PolicyUrl.tryParse(_guide));
      await tester.tap(find.text('Help & user guide'));
      await tester.pumpAndSettle();
      expect(find.text('No app is set up to open that.'), findsOneWidget);
    });

    testWidgets('no guide, no Help section, and no gap left for it', (
      tester,
    ) async {
      await pumpAbout(tester);
      expect(find.text('HELP'), findsNothing);
      expect(find.text('Help & user guide'), findsNothing);
      // The privacy section follows Application by one section gap.
      final cards = find.byType(SettingsCard);
      final application = tester.getBottomLeft(cards.at(0)).dy;
      final privacy = tester.getTopLeft(find.text('PRIVACY & SUPPORT')).dy;
      expect(privacy - application, 24);
    });

    testWidgets('in Chinese', (tester) async {
      await pumpAbout(
        tester,
        help: PolicyUrl.tryParse(_guide),
        locale: const Locale('zh'),
      );
      expect(find.text('帮助'), findsOneWidget);
      expect(find.text('帮助与使用指南'), findsOneWidget);
      expect(find.text('如何安装、设置和使用各个工具'), findsOneWidget);
    });
  });
}
