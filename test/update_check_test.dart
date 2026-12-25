import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:buddy/core/apk_abi.dart';
import 'package:buddy/core/dist_channel.dart';
import 'package:buddy/core/semver.dart';
import 'package:buddy/core/support_config.dart' show MsStoreProductId;
import 'package:buddy/core/user_agent.dart';
import 'package:buddy/services/update/app_store_storefront.dart';
import 'package:buddy/services/update/device_abis.dart';
import 'package:buddy/services/update/iso_3166_alpha.dart';
import 'package:buddy/services/update/update_action.dart';
import 'package:buddy/services/update/update_checker.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

/// Serves one answer for every request and records what was asked.
class _Answer implements HttpClientAdapter {
  _Answer(this.status, this.body, {this.contentType = 'application/json'});

  /// Throws [error] instead of answering.
  _Answer.failing(this.error) : status = 0, body = '', contentType = '';

  final int status;
  final String body;
  final String contentType;
  DioException Function(RequestOptions options)? error;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (error case final error?) throw error(options);
    return ResponseBody.fromString(
      body,
      status,
      headers: {
        Headers.contentTypeHeader: [contentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

const _notes = 'https://github.com/asingingbird/buddy/releases/tag/v1.2.0';
const _download =
    'https://github.com/asingingbird/buddy/releases/download/v1.2.0';

/// The website's latest.json, as tool/release/latest_json.py writes it.
String _latest(String version, {Object? notes = _notes, Object? downloads}) =>
    jsonEncode({
      'version': version,
      'notes': notes,
      'downloads':
          downloads ??
          {
            'apk': {
              for (final abi in apkAbis) abi: '$_download/app-$abi-release.apk',
            },
            'dmg': '$_download/Buddy.dmg',
            'windows': '$_download/Buddy-setup.exe',
            'flatpak': '$_download/io.github.asingingbird.buddy-1.2.0.flatpak',
            'deb': 'https://asingingbird.github.io/buddy/apt',
          },
    });

String _lookup(String version, {Object? page = _storePage}) => jsonEncode({
  'resultCount': 1,
  'results': [
    {
      'version': version,
      'trackViewUrl': page,
      'bundleId': 'io.github.asingingbird.Buddy',
    },
  ],
});

const _storePage = 'https://apps.apple.com/us/app/buddy/id123456789?uo=4';

/// The hosts each install source may reach: the check's request, and every
/// page its result or row opens.
const _ownHosts = {
  UpdateSource.appleLookup: {'itunes.apple.com', 'apps.apple.com'},
  UpdateSource.website: {'asingingbird.github.io', 'github.com'},
  UpdateSource.googlePlay: {'play.google.com'},
  UpdateSource.microsoftStore: {'apps.microsoft.com'},
  UpdateSource.flathub: {'flathub.org'},
};

/// The store-app schemes each source may open.
const _ownSchemes = {
  UpdateSource.googlePlay: 'market',
  UpdateSource.microsoftStore: 'ms-windows-store',
  UpdateSource.flathub: 'appstream',
};

/// No header of [request] names the app (owner, 2026-11-26); its address
/// may, as it must say what it asks for.
void _namesNoApp(RequestOptions request) {
  for (final MapEntry(:key, :value) in request.headers.entries) {
    expect('$key: $value'.toLowerCase(), isNot(contains('buddy')), reason: key);
  }
}

void main() {
  // The App Store builds read the storefront through a platform channel,
  // answered here by a fake runner (or by none).
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the APK\'s ABI', () {
    test('each Android ABI an APK is built for names its file', () {
      expect(apkAbiOf(Abi.androidArm64), 'arm64-v8a');
      expect(apkAbiOf(Abi.androidArm), 'armeabi-v7a');
      expect(apkAbiOf(Abi.androidX64), 'x86_64');
      expect(
        [Abi.androidArm64, Abi.androidArm, Abi.androidX64].map(apkAbiOf),
        apkAbis,
      );
    });

    // CH-10 (owner, 2026-11-27, note: "show a dialog before downloading,
    // let uer choose"): the APK marked best for the device.
    test('the best APK is the first the device runs that the release has, '
        'else the running build\'s', () {
      const all = ['arm64-v8a', 'armeabi-v7a', 'x86_64'];
      for (final (offered, supported, running, best) in [
        // A 64-bit ARM phone, even running the 32-bit APK.
        (
          all,
          ['arm64-v8a', 'armeabi-v7a', 'armeabi'],
          'armeabi-v7a',
          'arm64-v8a',
        ),
        // A 32-bit phone.
        (all, ['armeabi-v7a', 'armeabi'], 'armeabi-v7a', 'armeabi-v7a'),
        // An x86 Chromebook that also translates ARM.
        (all, ['x86_64', 'x86', 'arm64-v8a', 'armeabi-v7a'], null, 'x86_64'),
        // The release has no arm64 APK this time.
        (
          ['armeabi-v7a', 'x86_64'],
          ['arm64-v8a', 'armeabi-v7a'],
          null,
          'armeabi-v7a',
        ),
        // Android's list unread: the type this build runs as.
        (all, null, 'armeabi-v7a', 'armeabi-v7a'),
        (all, null, null, null),
        (['x86_64'], null, 'arm64-v8a', null),
        (all, ['riscv64'], 'arm64-v8a', null),
      ]) {
        expect(
          bestApkAbi(offered, supported: supported, running: running),
          best,
          reason: '$offered $supported $running',
        );
      }
      expect(apkRunsOn('arm64-v8a', ['armeabi-v7a', 'armeabi']), isFalse);
      expect(apkRunsOn('armeabi-v7a', ['arm64-v8a', 'armeabi-v7a']), isTrue);
      expect(apkRunsOn('x86_64', null), isTrue);
    });

    // SET-54.14 (owner, 2026-11-28, A): each split APK's versionCode is its
    // ABI's code (armeabi-v7a 1, arm64-v8a 2, x86_64 4) × 1000 + the build
    // number, and Android won't install a lower one over the running build.
    test('an APK for a lower ABI than the running build\'s can\'t replace '
        'it, and is never the best', () {
      for (final (abi, running, installs) in [
        ('armeabi-v7a', 'arm64-v8a', false),
        ('armeabi-v7a', 'x86_64', false),
        ('arm64-v8a', 'x86_64', false),
        ('arm64-v8a', 'armeabi-v7a', true),
        ('x86_64', 'arm64-v8a', true),
        ('x86_64', 'armeabi-v7a', true),
        for (final abi in apkAbis) (abi, abi, true),
        // Off Android, or an ABI no APK is built for: nothing to compare.
        for (final abi in apkAbis) (abi, null, true),
        ('riscv64', 'arm64-v8a', true),
      ]) {
        expect(
          apkInstallsOver(abi, running),
          installs,
          reason: '$abi over $running',
        );
      }
      for (final (offered, supported, running, best) in [
        // A 64-bit ARM build; the release has no arm64 APK this time.
        (
          ['armeabi-v7a', 'x86_64'],
          ['arm64-v8a', 'armeabi-v7a', 'armeabi'],
          'arm64-v8a',
          null,
        ),
        // An x86 Chromebook's build; the release has only the ARM APKs.
        (
          ['arm64-v8a', 'armeabi-v7a'],
          ['x86_64', 'arm64-v8a', 'armeabi-v7a'],
          'x86_64',
          null,
        ),
        // A 32-bit build on a 64-bit phone still gets the 64-bit one.
        (
          ['arm64-v8a', 'armeabi-v7a'],
          ['arm64-v8a', 'armeabi-v7a', 'armeabi'],
          'armeabi-v7a',
          'arm64-v8a',
        ),
      ]) {
        expect(
          bestApkAbi(offered, supported: supported, running: running),
          best,
          reason: '$offered $supported $running',
        );
      }
    });

    group('the device\'s ABIs, from the Android runner', () {
      void runner(Future<Object?> Function(MethodCall call)? answer) =>
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(deviceAbisChannel, answer);
      tearDown(() => runner(null));

      test('are read best first', () async {
        runner((call) async {
          expect(call.method, 'supportedAbis');
          return ['arm64-v8a', 'armeabi-v7a', 'armeabi'];
        });
        expect(await deviceAbis(), ['arm64-v8a', 'armeabi-v7a', 'armeabi']);
      });

      test('no runner, no list, an empty one, an error or no answer in '
          'time read as unknown', () async {
        for (final answer in <Future<Object?> Function(MethodCall)?>[
          null,
          (_) async => null,
          (_) async => <Object?>[],
          (_) async => throw PlatformException(code: 'x'),
        ]) {
          runner(answer);
          expect(await deviceAbis(), isNull);
        }
        runner((_) => Completer<Object?>().future);
        expect(
          await deviceAbis(timeout: const Duration(milliseconds: 20)),
          isNull,
        );
      });
    });

    test('other ABIs have no APK', () {
      for (final abi in Abi.values) {
        if ({Abi.androidArm64, Abi.androidArm, Abi.androidX64}.contains(abi)) {
          continue;
        }
        expect(apkAbiOf(abi), isNull, reason: '$abi');
      }
    });

    test('the checker takes the running binary\'s ABI by default', () {
      expect(UpdateChecker().apkAbi, apkAbiOf(Abi.current()));
      // As an Android binary would: off Android the default is null either
      // way.
      final running = UpdateChecker.runningAbi;
      addTearDown(() => UpdateChecker.runningAbi = running);
      UpdateChecker.runningAbi = () => Abi.androidX64;
      expect(UpdateChecker().apkAbi, 'x86_64');
      expect(UpdateChecker(abi: Abi.androidArm).apkAbi, 'armeabi-v7a');
    });
  });

  group('DIST_CHANNEL', () {
    test('every channel parses by its name, surrounding spaces trimmed', () {
      expect(
        [
          'play',
          'apk',
          'appstore',
          'macappstore',
          'dmg',
          'msstore',
          'windows',
          'deb',
          'flatpak',
          'flathub',
        ].map(DistChannel.tryParse),
        DistChannel.values,
      );
      expect(DistChannel.tryParse(' apk\n'), DistChannel.apk);
    });

    test('an unset, blank or unknown channel is none, never a guess', () {
      for (final raw in [null, '', '  ', 'Play', 'APK', 'google', 'ios']) {
        expect(DistChannel.tryParse(raw), isNull, reason: '$raw');
      }
    });

    test('each channel has the one source it was installed from', () {
      expect(
        {for (final c in DistChannel.values) c: c.source},
        {
          DistChannel.play: UpdateSource.googlePlay,
          DistChannel.apk: UpdateSource.website,
          DistChannel.appstore: UpdateSource.appleLookup,
          DistChannel.macappstore: UpdateSource.appleLookup,
          DistChannel.dmg: UpdateSource.website,
          DistChannel.msstore: UpdateSource.microsoftStore,
          DistChannel.windows: UpdateSource.website,
          DistChannel.deb: UpdateSource.website,
          DistChannel.flatpak: UpdateSource.website,
          DistChannel.flathub: UpdateSource.flathub,
        },
      );
      // The stores that update Buddy themselves are never asked.
      expect(UpdateSource.values.where((s) => s.asks), [
        UpdateSource.appleLookup,
        UpdateSource.website,
      ]);
    });

    DistChannel? resolve(
      String define, {
      bool linux = true,
      Map<String, String> environment = const {},
      Set<String> files = const {},
    }) => resolveDistChannel(
      define,
      linux: linux,
      environment: environment,
      fileExists: files.contains,
    );

    test(
      'the release\'s Linux binary is the .deb outside a Flatpak sandbox',
      () {
        expect(resolve('deb'), DistChannel.deb);
        expect(resolve('flatpak'), DistChannel.deb);
        expect(
          resolve('deb', environment: {'FLATPAK_ID': ' '}),
          DistChannel.deb,
        );
      },
    );

    test('in a sandbox (FLATPAK_ID or /.flatpak-info) it is the .flatpak '
        'bundle, never Flathub\'s build', () {
      expect(
        resolve(
          'deb',
          environment: {'FLATPAK_ID': 'io.github.asingingbird.buddy'},
        ),
        DistChannel.flatpak,
      );
      expect(resolve('deb', files: {'/.flatpak-info'}), DistChannel.flatpak);
      expect(
        resolve('flatpak', files: {'/.flatpak-info'}),
        DistChannel.flatpak,
      );
    });

    test('only a flathub define is Flathub\'s build, sandbox or not', () {
      expect(
        resolve('flathub', files: {'/.flatpak-info'}),
        DistChannel.flathub,
      );
      expect(resolve('flathub'), DistChannel.flathub);
    });

    test('other channels, and every channel off Linux, are taken as built', () {
      expect(
        resolve('play', environment: {'FLATPAK_ID': 'x'}),
        DistChannel.play,
      );
      expect(
        resolve(
          'deb',
          linux: false,
          environment: {'FLATPAK_ID': 'io.github.asingingbird.buddy'},
        ),
        DistChannel.deb,
      );
      expect(resolve('dmg', linux: false), DistChannel.dmg);
      expect(resolve('', environment: {'FLATPAK_ID': 'x'}), isNull);
    });

    test('a Microsoft Store product id is twelve letters and digits', () {
      expect(
        MsStoreProductId.tryParse(' 9nblggh4nns1 ')?.value,
        '9NBLGGH4NNS1',
      );
      for (final bad in [
        null,
        '',
        '9NBLGGH4NNS',
        '9NBLGGH4NNS12',
        '9NBL/GH4NNS1',
      ]) {
        expect(MsStoreProductId.tryParse(bad), isNull, reason: '$bad');
      }
    });
  });

  group('SemVer', () {
    SemVer v(String raw) => SemVer.tryParse(raw)!;

    test('parses the specification\'s shapes and refuses the rest', () {
      expect('${v('1.2.3')}', '1.2.3');
      expect('${v('1.0.0-beta.2')}', '1.0.0-beta.2');
      // Build metadata takes no part in ordering, and isn't shown.
      expect('${v('1.0.0+20261126')}', '1.0.0');
      for (final bad in [
        'v1.2.3',
        '1.2',
        '1',
        '01.2.3',
        '1.02.3',
        '1.2.3-01',
        '1.2.3-',
        '1.2.3.4',
        '',
        'latest',
        '99999999999999999999.0.0',
      ]) {
        expect(SemVer.tryParse(bad), isNull, reason: bad);
      }
    });

    test('orders by precedence, not as text', () {
      // semver.org §11's own example, then numbers wider than one digit.
      final ordered = [
        '1.0.0-alpha',
        '1.0.0-alpha.1',
        '1.0.0-alpha.beta',
        '1.0.0-beta',
        '1.0.0-beta.2',
        '1.0.0-beta.11',
        '1.0.0-rc.1',
        '1.0.0',
        '1.0.1',
        '1.9.0',
        '1.10.0',
        '1.11.0',
        '2.0.0-1',
        '2.0.0-99999999999999999999',
        '2.0.0',
        '10.0.0',
      ].map(v).toList();
      for (var i = 0; i < ordered.length; i++) {
        for (var j = 0; j < ordered.length; j++) {
          expect(
            ordered[i].compareTo(ordered[j]).sign,
            i.compareTo(j).sign,
            reason: '${ordered[i]} vs ${ordered[j]}',
          );
        }
      }
    });

    test('versions differing only in build metadata are equal', () {
      expect(v('1.2.3+a'), v('1.2.3+b'));
      expect(v('1.2.3+a') > v('1.2.3'), isFalse);
      expect(v('1.2.3+a').hashCode, v('1.2.3').hashCode);
    });
  });

  group('the website\'s latest.json (the downloads and the .deb)', () {
    Future<UpdateCheckResult> check(
      _Answer answer, {
      String running = '1.0.0',
      DistChannel channel = DistChannel.apk,
      Abi abi = Abi.androidArm64,
      bool? missingIsUpToDate,
    }) => UpdateChecker(
      adapter: answer,
      running: running,
      abi: abi,
      missingIsUpToDate: missingIsUpToDate ?? true,
    ).check(channel);

    test('asks the website for latest.json with the neutral agent, no '
        'version or app name in its headers, no cookie, and the 8 s '
        'bounds', () async {
      final answer = _Answer(200, _latest('1.0.0'));
      await check(answer);
      final request = answer.requests.single;
      expect(
        '${request.uri}',
        'https://asingingbird.github.io/buddy/latest.json',
      );
      expect(request.method, 'GET');
      expect(request.headers['User-Agent'], neutralUserAgent);
      _namesNoApp(request);
      final names = request.headers.keys.map((k) => k.toLowerCase());
      expect(names, isNot(contains('cookie')));
      expect(names, isNot(contains('authorization')));
      expect(request.data, isNull);
      expect(request.connectTimeout, const Duration(seconds: 8));
      expect(request.receiveTimeout, const Duration(seconds: 8));
    });

    test('the file is the one the website publishes', () {
      final site = RegExp(
        r'^site_url: (\S+)$',
        multiLine: true,
      ).firstMatch(File('website/mkdocs.yml').readAsStringSync())![1]!;
      expect(UpdateChecker.websiteLatest, Uri.parse('${site}latest.json'));
    });

    test('UPDATE_URL is read by a non-release build only', () {
      const test = 'http://192.168.1.5:8000/latest.json';
      final published = Uri.parse(
        'https://asingingbird.github.io/buddy/latest.json',
      );
      expect(UpdateChecker.latestFor(test, nonRelease: true), Uri.parse(test));
      expect(UpdateChecker.latestFor(test, nonRelease: false), published);
      expect(UpdateChecker.latestFor('', nonRelease: true), published);
      expect(UpdateChecker.latestFor('not a url', nonRelease: true), published);
      // This run has no define, so the live address is the published one.
      expect(UpdateChecker.websiteLatest, published);
    });

    // SET-57 line 15: tests run in debug mode, where the gate is true
    // whatever it says, so only the source can show that a release build
    // ignores the define (owner, 2026-11-30, UPDATE-URL-BUILD A).
    test('a release build ignores UPDATE_URL: the gate is debug or profile '
        'only, and the define is read only through it', () {
      String code(File file) => file
          .readAsStringSync()
          // Only the code counts, not what comments say.
          .replaceAll(RegExp(r'//[^\n]*'), '')
          .replaceAll(RegExp(r'\s+'), ' ');
      final checker = code(File('lib/services/update/update_checker.dart'));
      expect(
        checker,
        contains('static const _readsUpdateUrl = kDebugMode || kProfileMode;'),
      );
      expect(
        checker,
        contains(
          'static Uri get websiteLatest => '
          'latestFor(_updateUrl, nonRelease: _readsUpdateUrl);',
        ),
      );
      expect(
        RegExp(r'\b_updateUrl\b').allMatches(checker),
        hasLength(2),
        reason: 'declared, and read by websiteLatest only',
      );
      expect(RegExp(r'\b_readsUpdateUrl\b').allMatches(checker), hasLength(2));
      final readers = [
        for (final file in Directory('lib').listSync(recursive: true))
          if (file is File &&
              file.path.endsWith('.dart') &&
              code(file).contains("fromEnvironment('UPDATE_URL')"))
            file.path.replaceAll(r'\', '/'),
      ];
      expect(readers, ['lib/services/update/update_checker.dart']);
    });

    test('a newer version is available, with this channel\'s download and '
        'the notes', () async {
      for (final (channel, file) in [
        (DistChannel.apk, 'app-arm64-v8a-release.apk'),
        (DistChannel.dmg, 'Buddy.dmg'),
        (DistChannel.windows, 'Buddy-setup.exe'),
        (DistChannel.flatpak, 'io.github.asingingbird.buddy-1.2.0.flatpak'),
      ]) {
        final result =
            await check(_Answer(200, _latest('1.2.0')), channel: channel)
                as UpdateAvailable;
        expect('${result.version}', '1.2.0');
        expect(result.page, Uri.parse('$_download/$file'), reason: '$channel');
        expect(result.notes, Uri.parse(_notes));
      }
    });

    test('an .apk build gets every APK the release lists, by ABI, to choose '
        'from; the other downloads get none', () async {
      final result =
          await check(_Answer(200, _latest('1.2.0'))) as UpdateAvailable;
      expect(result.apks, {
        for (final abi in apkAbis)
          abi: Uri.parse('$_download/app-$abi-release.apk'),
      });
      expect(result.apks.keys, apkAbis);
      // One off the release's hosts, or not https, is left out.
      final some =
          await check(
                _Answer(
                  200,
                  _latest(
                    '1.2.0',
                    downloads: {
                      'apk': {
                        'arm64-v8a': '$_download/app-arm64-v8a-release.apk',
                        'armeabi-v7a': 'https://evil.test/app.apk',
                        'x86_64': 'http://github.com/x.apk',
                      },
                    },
                  ),
                ),
              )
              as UpdateAvailable;
      expect(some.apks.keys, ['arm64-v8a']);
      for (final channel in [DistChannel.dmg, DistChannel.flatpak]) {
        final other =
            await check(_Answer(200, _latest('1.2.0')), channel: channel)
                as UpdateAvailable;
        expect(other.apks, isEmpty, reason: '$channel');
      }
    });

    test('the same or an older version is up to date', () async {
      expect(await check(_Answer(200, _latest('1.0.0'))), isA<UpToDate>());
      expect(
        await check(_Answer(200, _latest('1.9.0')), running: '1.10.0'),
        isA<UpToDate>(),
      );
      // 1.10.0 is newer than 1.9.0, though it sorts first as text.
      expect(
        await check(_Answer(200, _latest('1.10.0')), running: '1.9.0'),
        isA<UpdateAvailable>(),
      );
    });

    // PLAT-44 line 17 (owner, 2026-11-30, PLAT-44.17 B, asked again after
    // CH-23 A): after the first release a 404 means latest.json or the site
    // is lost, and reading it as up to date hid every new version.
    test('no file (404) is up to date in a debug or profile build, and the '
        'error it is in a release build', () async {
      // This run is a debug build: the checker reads a 404 as up to date.
      expect(UpdateChecker().missingIsUpToDate, isTrue);
      expect(await check(_Answer(404, 'Not Found')), isA<UpToDate>());
      for (final channel in [
        DistChannel.apk,
        DistChannel.dmg,
        DistChannel.windows,
        DistChannel.flatpak,
        DistChannel.deb,
      ]) {
        await expectLater(
          check(
            _Answer(404, 'Not Found'),
            channel: channel,
            missingIsUpToDate: false,
          ),
          throwsA(
            isA<DioException>().having(
              (e) => e.response?.statusCode,
              'status',
              404,
            ),
          ),
          reason: '$channel',
        );
      }
      // Every other answer reads the same in both.
      for (final missingIsUpToDate in [true, false]) {
        expect(
          await check(
            _Answer(200, _latest('1.2.0')),
            missingIsUpToDate: missingIsUpToDate,
          ),
          isA<UpdateAvailable>(),
        );
        expect(
          await check(
            _Answer(200, _latest('1.0.0')),
            missingIsUpToDate: missingIsUpToDate,
          ),
          isA<UpToDate>(),
        );
        await expectLater(
          check(_Answer(500, ''), missingIsUpToDate: missingIsUpToDate),
          throwsA(isA<DioException>()),
        );
      }
    });

    // Tests run in debug mode, so only the source can show that a release
    // build reads a 404 as the error (PLAT-44.17 B).
    test('a release build reads a 404 as an error: the gate is debug or '
        'profile only, and the website check reads it', () {
      final checker = File('lib/services/update/update_checker.dart')
          .readAsStringSync()
          .replaceAll(RegExp(r'//[^\n]*'), '')
          .replaceAll(RegExp(r'\s+'), ' ');
      expect(
        checker,
        contains('static const _nonReleaseBuild = kDebugMode || kProfileMode;'),
      );
      expect(
        checker,
        contains(
          '@visibleForTesting this.missingIsUpToDate = _nonReleaseBuild,',
        ),
      );
      expect(
        RegExp(r'\b_nonReleaseBuild\b').allMatches(checker),
        hasLength(2),
        reason: 'declared, and the default only',
      );
      expect(checker, contains('missingIsNone: missingIsUpToDate,'));
      expect(
        RegExp(r'missingIsNone: (\w+)').allMatches(checker).map((m) => m[1]),
        ['missingIsUpToDate'],
        reason: 'the website check is the one that reads a 404 as none',
      );
      // The app's checker is made with the default.
      expect(
        File(
          'lib/features/settings/update_check_controller.dart',
        ).readAsStringSync(),
        contains('Provider<UpdateChecker>((ref) => UpdateChecker());'),
      );
    });

    test('RELEASE.md §4.1 says what a 404 reads as in each build', () {
      final runbook = File(
        'docs/RELEASE.md',
      ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
      expect(
        runbook,
        contains(
          'Until a release is published, the website has no `latest.json` '
          '(404). A debug or profile build reads that as up to date; a '
          'release build shows "Couldn\'t check for updates" with HTTP 404, '
          'as it would if the file went missing later (owner, 2026-11-30, '
          'PLAT-44.17 B).',
        ),
      );
      expect(runbook, isNot(contains('(404), which reads as up to date')));
    });

    test('a missing or foreign download gives the notes, then the releases '
        'page', () async {
      for (final download in [
        null,
        'https://evil.test/buddy.apk',
        'http://github.com/asingingbird/buddy/releases/download/v1.2.0/buddy.apk',
        'https://user@github.com/x.apk',
        'javascript:alert(1)',
        42,
      ]) {
        final result =
            await check(
                  _Answer(
                    200,
                    _latest(
                      '1.2.0',
                      downloads: {
                        'apk': {'arm64-v8a': download},
                      },
                    ),
                  ),
                )
                as UpdateAvailable;
        expect(result.page, Uri.parse(_notes), reason: '$download');
      }
      final result =
          await check(
                _Answer(
                  200,
                  _latest(
                    '1.2.0',
                    notes: 'https://evil.test/notes',
                    downloads: 'none',
                  ),
                ),
              )
              as UpdateAvailable;
      final page = Uri.parse(
        'https://github.com/asingingbird/buddy/releases/latest',
      );
      expect(result.page, page);
      expect(result.notes, page);
    });

    test('an .apk build\'s page, where it falls back to, is the APK of the '
        'ABI it runs as', () async {
      for (final (abi, file) in [
        (Abi.androidArm64, 'app-arm64-v8a-release.apk'),
        (Abi.androidArm, 'app-armeabi-v7a-release.apk'),
        (Abi.androidX64, 'app-x86_64-release.apk'),
      ]) {
        final result =
            await check(_Answer(200, _latest('1.2.0')), abi: abi)
                as UpdateAvailable;
        expect(result.page, Uri.parse('$_download/$file'), reason: '$abi');
        expect(result.notes, Uri.parse(_notes));
      }
    });

    // The page Download version opens when the release lists no APK, or
    // none that runs on the device (REG-315.7 A; about_update_help_test).
    test('for an ABI the file doesn\'t list, or no ABI list, the page is the '
        'release page', () async {
      final others = {
        for (final abi in apkAbis)
          if (abi != 'arm64-v8a') abi: '$_download/app-$abi-release.apk',
      };
      for (final (abi, apk) in <(Abi, Object?)>[
        // Its own APK is missing; the others are there.
        (Abi.androidArm64, others),
        // No APK is built for these ABIs.
        (Abi.androidIA32, null),
        (Abi.androidRiscv64, null),
        // Not an Android binary at all.
        (Abi.linuxX64, null),
        // A single file is not a list by ABI.
        (Abi.androidArm64, '$_download/app-arm64-v8a-release.apk'),
        (Abi.androidArm64, <String, Object?>{}),
      ]) {
        final result =
            await check(
                  _Answer(
                    200,
                    _latest(
                      '1.2.0',
                      downloads: {
                        'apk':
                            apk ??
                            {
                              for (final a in apkAbis)
                                a: '$_download/app-$a-release.apk',
                            },
                      },
                    ),
                  ),
                  abi: abi,
                )
                as UpdateAvailable;
        expect(result.page, Uri.parse(_notes), reason: '$abi $apk');
      }
    });

    test('the other downloads take no ABI', () async {
      final result =
          await check(
                _Answer(200, _latest('1.2.0')),
                channel: DistChannel.dmg,
                abi: Abi.linuxX64,
              )
              as UpdateAvailable;
      expect(result.page, Uri.parse('$_download/Buddy.dmg'));
    });

    test('a malformed file is a FormatException', () async {
      for (final body in [
        'not json',
        '',
        '[]',
        '{}',
        jsonEncode({'version': 12}),
        _latest('v1.2.0'),
        _latest('1.2'),
        _latest('nightly'),
      ]) {
        await expectLater(
          check(_Answer(200, body)),
          throwsA(isA<FormatException>()),
          reason: body,
        );
      }
    });

    test(
      'a failed request keeps its DioException (timeout, offline, 403)',
      () async {
        await expectLater(
          check(
            _Answer.failing(
              (o) => DioException.receiveTimeout(
                timeout: const Duration(seconds: 8),
                requestOptions: o,
              ),
            ),
          ),
          throwsA(
            isA<DioException>().having(
              (e) => e.type,
              'type',
              DioExceptionType.receiveTimeout,
            ),
          ),
        );
        await expectLater(
          check(
            _Answer.failing(
              (o) => DioException.connectionError(
                requestOptions: o,
                reason: 'offline',
              ),
            ),
          ),
          throwsA(isA<DioException>()),
        );
        await expectLater(
          check(_Answer(403, 'Forbidden')),
          throwsA(
            isA<DioException>().having(
              (e) => e.response?.statusCode,
              'status',
              403,
            ),
          ),
        );
      },
    );

    test('Buddy reads what the Docs workflow writes', () async {
      final run = await Process.run('python3', [
        '-I',
        'tool/release/latest_json.py',
        '--tag',
        'v1.2.0',
        for (final abi in apkAbis) ...['--asset', 'app-$abi-release.apk'],
        '--asset',
        'io.github.asingingbird.buddy-1.2.0.flatpak',
        '--asset',
        'buddy_1.2.0_amd64.deb',
        '--apt',
      ]);
      expect(run.exitCode, 0, reason: '${run.stderr}');
      for (final (channel, abi, page) in [
        (
          DistChannel.apk,
          Abi.androidArm64,
          '$_download/app-arm64-v8a-release.apk',
        ),
        (
          DistChannel.apk,
          Abi.androidArm,
          '$_download/app-armeabi-v7a-release.apk',
        ),
        (DistChannel.apk, Abi.androidX64, '$_download/app-x86_64-release.apk'),
        (DistChannel.apk, Abi.androidIA32, _notes),
        (
          DistChannel.flatpak,
          Abi.linuxX64,
          '$_download/io.github.asingingbird.buddy-1.2.0.flatpak',
        ),
        // No .dmg uploaded: the release page, which lists what is.
        (DistChannel.dmg, Abi.macosArm64, _notes),
      ]) {
        final result =
            await check(
                  _Answer(200, run.stdout as String),
                  channel: channel,
                  abi: abi,
                )
                as UpdateAvailable;
        expect(result.page, Uri.parse(page), reason: '$channel $abi');
        expect(result.notes, Uri.parse(_notes));
      }
    });
  });

  group('the Docs workflow\'s latest.json', () {
    Future<Map<String, dynamic>> write(List<String> args) async {
      final run = await Process.run('python3', [
        '-I',
        'tool/release/latest_json.py',
        ...args,
      ]);
      expect(run.exitCode, 0, reason: '${run.stderr}');
      return jsonDecode(run.stdout as String) as Map<String, dynamic>;
    }

    test('links each channel\'s one asset on the public release, the apt '
        'repository for the .deb, and the release page for the rest', () async {
      final file = await write([
        '--tag',
        'v1.4.0',
        for (final asset in [
          'app-arm64-v8a-release.apk',
          'app-x86_64-release.apk',
          // No APK is built for 32-bit x86; x86 is not x86_64.
          'app-x86-release.apk',
          'Buddy-1.4.0.dmg',
          'Buddy Setup 1.4.0.exe',
          'Buddy.msix',
          'io.github.asingingbird.buddy-1.4.0.flatpak',
          'buddy_1.4.0_amd64.deb',
        ]) ...['--asset', asset],
        '--apt',
      ]);
      const page = 'https://github.com/asingingbird/buddy/releases/tag/v1.4.0';
      const download =
          'https://github.com/asingingbird/buddy/releases/download/v1.4.0';
      expect(file, {
        'version': '1.4.0',
        'notes': page,
        'downloads': {
          // One APK per ABI, by ABI; armeabi-v7a wasn't uploaded.
          'apk': {
            'arm64-v8a': '$download/app-arm64-v8a-release.apk',
            'x86_64': '$download/app-x86_64-release.apk',
          },
          'dmg': '$download/Buddy-1.4.0.dmg',
          'windows': '$download/Buddy%20Setup%201.4.0.exe',
          'flatpak': '$download/io.github.asingingbird.buddy-1.4.0.flatpak',
          'deb': 'https://asingingbird.github.io/buddy/apt',
        },
      });
    });

    test('lists each ABI\'s one APK by the ABI its name carries, whatever '
        'the rest of its name, and leaves out an ABI with two', () async {
      final file = await write([
        '--tag',
        'v1.4.0',
        for (final asset in [
          'buddy-1.4.0-arm64-v8a.apk',
          'Buddy_armeabi-v7a.apk',
          'Buddy_armeabi-v7a-old.apk',
          'app-x86_64-release.apk',
          // Not an APK.
          'arm64-v8a.txt',
        ]) ...['--asset', asset],
      ]);
      const download =
          'https://github.com/asingingbird/buddy/releases/download/v1.4.0';
      expect((file['downloads'] as Map)['apk'], {
        'arm64-v8a': '$download/buddy-1.4.0-arm64-v8a.apk',
        'x86_64': '$download/app-x86_64-release.apk',
      });
      final none = await write(['--tag', 'v1.4.0']);
      expect((none['downloads'] as Map)['apk'], <String, Object?>{});
    });

    test('the script, the app and the release workflow name the same ABIs', () {
      final script = File('tool/release/latest_json.py').readAsStringSync();
      expect(
        RegExp(
          r'^APK_ABIS = \[(.*)\]$',
          multiLine: true,
        ).firstMatch(script)![1]!.split(', ').map((q) => q.replaceAll("'", '')),
        apkAbis,
      );
      final workflow = File('.github/workflows/release.yml').readAsStringSync();
      expect(workflow, contains('for abi in ${apkAbis.join(' ')}; do'));
      expect(
        workflow,
        contains(
          'test -f "build/app/outputs/flutter-apk/app-\$abi-release.apk"',
        ),
      );
    });

    test('without the apt repository the .deb links its asset', () async {
      final file = await write([
        '--tag',
        'v1.4.0',
        '--asset',
        'buddy_1.4.0_amd64.deb',
      ]);
      expect(
        (file['downloads'] as Map)['deb'],
        'https://github.com/asingingbird/buddy/releases/download/v1.4.0/'
        'buddy_1.4.0_amd64.deb',
      );
    });

    // SET-51.10 (owner, 2026-11-27, A): the .flatpak's download is the
    // bundle named for the release, the file Buddy's command installs.
    test('the .flatpak links only the bundle named for its version', () async {
      const download =
          'https://github.com/asingingbird/buddy/releases/download/v1.4.0';
      const page = 'https://github.com/asingingbird/buddy/releases/tag/v1.4.0';
      for (final (assets, link) in [
        (
          ['io.github.asingingbird.buddy-1.4.0.flatpak'],
          '$download/io.github.asingingbird.buddy-1.4.0.flatpak',
        ),
        // Unversioned, or another release's: not the file the command names.
        (['io.github.asingingbird.buddy.flatpak'], page),
        (['io.github.asingingbird.buddy-1.3.0.flatpak'], page),
        (
          [
            'io.github.asingingbird.buddy.flatpak',
            'io.github.asingingbird.buddy-1.4.0.flatpak',
          ],
          '$download/io.github.asingingbird.buddy-1.4.0.flatpak',
        ),
      ]) {
        final file = await write([
          '--tag',
          'v1.4.0',
          for (final asset in assets) ...['--asset', asset],
        ]);
        expect((file['downloads'] as Map)['flatpak'], link, reason: '$assets');
      }
      final beta = await write([
        '--tag',
        'v2.0.0-beta.1',
        '--asset',
        'io.github.asingingbird.buddy-2.0.0-beta.1.flatpak',
      ]);
      expect(
        (beta['downloads'] as Map)['flatpak'],
        'https://github.com/asingingbird/buddy/releases/download/v2.0.0-beta.1/'
        'io.github.asingingbird.buddy-2.0.0-beta.1.flatpak',
      );
    });

    test('a tag that is not v<semantic version> writes nothing', () async {
      for (final tag in ['nightly', 'v1.4', 'released']) {
        final run = await Process.run('python3', [
          '-I',
          'tool/release/latest_json.py',
          '--tag',
          tag,
        ]);
        expect(run.exitCode, isNot(0), reason: tag);
        expect(run.stdout, isEmpty, reason: tag);
      }
    });

    test('the workflow writes it into the published site, from the public '
        'release\'s assets, before publishing', () {
      final docs = File('.github/workflows/docs.yml').readAsStringSync();
      final write = docs.indexOf('- name: Write latest.json');
      final publish = docs.indexOf('- name: Publish to');
      expect(
        write,
        greaterThan(docs.indexOf('- name: Add the apt repository')),
      );
      expect(write, lessThan(publish));
      final step = docs.substring(write, publish);
      expect(step, contains("if: steps.target.outputs.tag != ''"));
      expect(step, contains('--repo "\$GITHUB_REPOSITORY"'));
      expect(step, contains('build/website/apt/InRelease'));
      expect(
        step,
        contains(
          'python3 tool/release/latest_json.py "\${args[@]}" > '
          'build/website/latest.json',
        ),
      );
    });

    // PLAT-33 line 7: a public release that couldn't be read (not made yet,
    // or a draft) gave no assets and no error, and the site went live with
    // every download pointing at a release page that wasn't there.
    group('the workflow\'s step, run with gh faked', () {
      late Directory dir;
      setUp(() async {
        dir = await Directory.systemTemp.createTemp('latest-json-step-');
        await Directory('${dir.path}/tool/release').create(recursive: true);
        await File(
          'tool/release/latest_json.py',
        ).copy('${dir.path}/tool/release/latest_json.py');
        await Directory('${dir.path}/build/website').create(recursive: true);
      });
      tearDown(() => dir.delete(recursive: true));

      /// The step's own script, from docs.yml, with `gh` answering [gh] (a
      /// shell function: no GitHub is asked).
      Future<ProcessResult> step(String gh) {
        final docs =
            loadYaml(File('.github/workflows/docs.yml').readAsStringSync())
                as YamlMap;
        final steps =
            ((docs['jobs'] as YamlMap)['build'] as YamlMap)['steps']
                as YamlList;
        final script =
            steps.cast<YamlMap>().firstWhere(
                  (s) => s['name'] == 'Write latest.json',
                )['run']
                as String;
        return Process.run(
          '/bin/bash',
          ['-c', 'gh() { $gh; }\n$script'],
          workingDirectory: dir.path,
          environment: {
            'TAG': 'v1.4.0',
            'GITHUB_REPOSITORY': 'asingingbird/buddy',
          },
        );
      }

      File latest() => File('${dir.path}/build/website/latest.json');

      test(
        'a release it can\'t read fails it, and writes no latest.json',
        () async {
          final run = await step('echo "release not found" >&2; return 1');
          expect(run.exitCode, isNot(0));
          expect('${run.stdout}', contains('::error::'));
          expect('${run.stdout}', contains('v1.4.0'));
          expect(latest().existsSync(), isFalse);
        },
      );

      // PLAT-43: §9.2 marks a rolled-back release's public release a
      // pre-release; a later run that still found it stable in buddy (a
      // hand run with no tag) re-published it, offering the pulled build to
      // every download build again and serving it at /apt.
      test('a public release marked a pre-release (rolled back) fails it, '
          'and writes no latest.json', () async {
        final run = await step(r'''
case "$*" in
  *isPrerelease*) echo true ;;
  *) printf '%s\n' Buddy.dmg buddy_1.4.0_amd64.deb ;;
esac''');
        expect(run.exitCode, isNot(0));
        expect('${run.stdout}', contains('::error::'));
        expect(
          '${run.stdout}',
          contains('v1.4.0 in asingingbird/buddy is a pre-release'),
        );
        expect(latest().existsSync(), isFalse);
      });

      test('a release it reads links its downloads', () async {
        final run = await step(
          r"printf '%s\n' Buddy.dmg buddy_1.4.0_amd64.deb",
        );
        expect(run.exitCode, 0, reason: '${run.stderr}');
        final file =
            jsonDecode(latest().readAsStringSync()) as Map<String, Object?>;
        final downloads = file['downloads']! as Map<String, Object?>;
        const release =
            'https://github.com/asingingbird/buddy/releases/download/v1.4.0';
        expect(downloads['dmg'], '$release/Buddy.dmg');
        expect(downloads['deb'], '$release/buddy_1.4.0_amd64.deb');
      });
    }, skip: !Platform.isLinux && !Platform.isMacOS);
  });

  group('Apple lookup (the App Store builds)', () {
    Future<UpdateCheckResult> check(
      _Answer answer, {
      String running = '1.0.0',
      DistChannel channel = DistChannel.appstore,
    }) => UpdateChecker(adapter: answer, running: running).check(channel);

    test('asks Apple by bundle id, with the neutral agent, no version and '
        'no app name in its headers', () async {
      for (final channel in [DistChannel.appstore, DistChannel.macappstore]) {
        final answer = _Answer(200, _lookup('1.0.0'));
        await check(answer, channel: channel);
        final request = answer.requests.single;
        expect(
          '${request.uri}',
          'https://itunes.apple.com/lookup?bundleId=io.github.asingingbird.Buddy',
        );
        expect(request.headers['User-Agent'], neutralUserAgent);
        _namesNoApp(request);
        expect(request.connectTimeout, const Duration(seconds: 8));
      }
    });

    test('a newer store version is available, with its store page, though '
        'Apple answers as text/javascript', () async {
      final result =
          await check(
                _Answer(
                  200,
                  _lookup('1.2.0'),
                  contentType: 'text/javascript; charset=utf-8',
                ),
              )
              as UpdateAvailable;
      expect('${result.version}', '1.2.0');
      expect(result.page, Uri.parse(_storePage));
      expect(result.notes, isNull);
    });

    test('the same, an older or no listing is up to date', () async {
      expect(await check(_Answer(200, _lookup('1.0.0'))), isA<UpToDate>());
      expect(await check(_Answer(200, _lookup('0.9.0'))), isA<UpToDate>());
      expect(
        await check(_Answer(200, '{"resultCount":0,"results":[]}')),
        isA<UpToDate>(),
      );
    });

    test('a malformed answer or a store page off Apple is a '
        'FormatException', () async {
      for (final body in [
        'not json',
        '{}',
        '{"results":{}}',
        '{"results":[1]}',
        _lookup('1.2'),
        jsonEncode({
          'results': [
            {'trackViewUrl': _storePage},
          ],
        }),
        _lookup('1.2.0', page: 'https://evil.test/app'),
        _lookup('1.2.0', page: 'itms-apps://apps.apple.com/app/id1'),
        _lookup('1.2.0', page: null),
      ]) {
        await expectLater(
          check(_Answer(200, body)),
          throwsA(isA<FormatException>()),
          reason: body,
        );
      }
    });

    test('a 404 from Apple is an error, not up to date', () async {
      await expectLater(check(_Answer(404, '')), throwsA(isA<DioException>()));
    });

    // SET-51.14 (owner, 2026-11-27, C with the note "check the app store
    // that this app is downloaded. such as if the app is downloaded from jp
    // app store, check update from jp app store"): the lookup asks the
    // storefront of the device's App Store account, read through the
    // runner's channel; without one, no country, as before.
    group('in the storefront Buddy came from', () {
      late List<MethodCall> calls;
      void runner(Future<Object?> Function(MethodCall call)? answer) {
        calls = [];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              appStoreStorefrontChannel,
              answer == null
                  ? null
                  : (call) {
                      calls.add(call);
                      return answer(call);
                    },
            );
      }

      tearDown(() => runner(null));

      test('a Japanese storefront asks the Japanese store', () async {
        runner((_) async => 'JPN');
        for (final channel in [DistChannel.appstore, DistChannel.macappstore]) {
          final answer = _Answer(
            200,
            _lookup(
              '1.2.0',
              page: 'https://apps.apple.com/jp/app/buddy/id123456789?uo=4',
            ),
          );
          final result = await check(answer, channel: channel);
          expect(
            '${answer.requests.single.uri}',
            'https://itunes.apple.com/lookup?bundleId=io.github.asingingbird.Buddy'
                '&country=jp',
            reason: '$channel',
          );
          expect(
            (result as UpdateAvailable).page,
            Uri.parse('https://apps.apple.com/jp/app/buddy/id123456789?uo=4'),
          );
          _namesNoApp(answer.requests.single);
        }
        expect(calls.map((c) => c.method), ['countryCode', 'countryCode']);
      });

      test('no storefront, an unknown code or a failed read asks without '
          'a country', () async {
        for (final answer in <Future<Object?> Function(MethodCall)?>[
          null,
          (_) async => null,
          (_) async => '',
          (_) async => 'XKS',
          (_) async => 'JP',
          (_) async => throw PlatformException(code: 'storekit'),
        ]) {
          runner(answer);
          final request = _Answer(200, _lookup('1.0.0'));
          await check(request);
          expect(
            '${request.requests.single.uri}',
            'https://itunes.apple.com/lookup?bundleId=io.github.asingingbird.Buddy',
          );
        }
      });

      test(
        'a storefront that doesn\'t answer in time asks without one',
        () async {
          runner((_) => Completer<Object?>().future);
          expect(
            await appStoreCountry(timeout: const Duration(milliseconds: 20)),
            isNull,
          );
        },
      );

      test('the downloads never read it', () async {
        runner((_) async => 'JPN');
        for (final channel in DistChannel.values.where(
          (c) => c.source == UpdateSource.website,
        )) {
          final answer = _Answer(200, _latest('1.2.0'));
          await UpdateChecker(
            adapter: answer,
            abi: Abi.androidArm64,
          ).check(channel);
          expect('${answer.requests.single.uri}', isNot(contains('country')));
        }
        expect(calls, isEmpty);
      });

      test('StoreKit\'s three-letter code becomes the two letters Apple\'s '
          'lookup takes', () {
        for (final (code, country) in [
          ('JPN', 'jp'),
          ('USA', 'us'),
          ('CHN', 'cn'),
          ('GBR', 'gb'),
          ('DEU', 'de'),
          ('HKG', 'hk'),
          ('TWN', 'tw'),
          ('usa', 'us'),
          (' FRA ', 'fr'),
        ]) {
          expect(storefrontCountry(code), country, reason: code);
        }
        for (final code in [null, '', 'US', 'XKS', 'ZZZ', 'JPN&x=1']) {
          expect(storefrontCountry(code), isNull, reason: code);
        }
        // Every code ISO 3166-1 assigns, each to its own two letters.
        expect(iso3166Alpha3ToAlpha2, hasLength(249));
        expect(iso3166Alpha3ToAlpha2.values.toSet(), hasLength(249));
        for (final MapEntry(:key, :value) in iso3166Alpha3ToAlpha2.entries) {
          expect(key, matches(RegExp(r'^[A-Z]{3}$')));
          expect(value, matches(RegExp(r'^[A-Z]{2}$')));
        }
      });
    });
  });

  group('each channel reaches only its own source', () {
    final msStore = MsStoreProductId.tryParse('9NBLGGH4NNS1');

    /// Every address [channel]'s Check for updates reaches: its request,
    /// when it asks, and the pages its result or row opens.
    Future<List<Uri>> reached(DistChannel channel) async {
      final uris = <Uri>[];
      if (!channel.source.asks) {
        // Asked anyway, a store's channel must refuse and request nothing.
        final answer = _Answer(200, _latest('1.2.0'));
        await expectLater(
          UpdateChecker(adapter: answer).check(channel),
          throwsArgumentError,
        );
        expect(answer.requests, isEmpty, reason: '$channel');
        return storePage(channel, msStore: msStore)!;
      }
      final answer = _Answer(
        200,
        channel.source == UpdateSource.appleLookup
            ? _lookup('1.2.0')
            : _latest('1.2.0'),
      );
      final result =
          await UpdateChecker(
                adapter: answer,
                running: '1.0.0',
                abi: Abi.androidArm64,
              ).check(channel)
              as UpdateAvailable;
      uris.addAll(answer.requests.map((r) => r.uri));
      final action = updateActionFor(channel, result);
      uris.addAll(action.open);
      if (action.notes case final notes?) uris.add(notes);
      if (action.route == UpdateRoute.apt) {
        // The .deb's way is apt, from the repository the website serves.
        expect(action.command, aptUpgradeCommand);
      }
      return uris;
    }

    for (final channel in DistChannel.values) {
      test('$channel', () async {
        final source = channel.source;
        final uris = await reached(channel);
        expect(uris, isNotEmpty);
        for (final uri in uris) {
          final own =
              _ownHosts[source]!.contains(uri.host) && uri.scheme == 'https' ||
              uri.scheme == _ownSchemes[source];
          expect(own, isTrue, reason: '$channel reached $uri');
        }
      });
    }

    test('the hosts and schemes are each one source\'s alone', () {
      final hosts = [for (final h in _ownHosts.values) ...h];
      expect(hosts.toSet(), hasLength(hosts.length));
    });
  });

  group('the stores that update Buddy themselves', () {
    test('Google Play opens the Play Store app, else its web page', () {
      expect(storePage(DistChannel.play)!.map((u) => '$u'), [
        'market://details?id=io.github.asingingbird.buddy',
        'https://play.google.com/store/apps/details?id=io.github.asingingbird.buddy',
      ]);
    });

    test('the Microsoft Store opens its app, else its web page, by product id; '
        'none without one', () {
      expect(
        storePage(
          DistChannel.msstore,
          msStore: MsStoreProductId.tryParse('9NBLGGH4NNS1'),
        )!.map((u) => '$u'),
        [
          'ms-windows-store://pdp/?productid=9NBLGGH4NNS1',
          'https://apps.microsoft.com/detail/9NBLGGH4NNS1',
        ],
      );
      expect(storePage(DistChannel.msstore), isNull);
    });

    test('Flathub opens the software center, else its web page', () {
      expect(storePage(DistChannel.flathub)!.map((u) => '$u'), [
        'appstream://io.github.asingingbird.buddy',
        'https://flathub.org/apps/io.github.asingingbird.buddy',
      ]);
    });

    test('every channel Buddy asks has no store page', () {
      for (final channel in DistChannel.values.where((c) => c.source.asks)) {
        expect(storePage(channel), isNull, reason: '$channel');
      }
    });
  });

  group('each asked channel\'s way to a newer version', () {
    final update = UpdateAvailable(
      version: SemVer.tryParse('1.2.0')!,
      page: Uri.parse(
        'https://github.com/asingingbird/buddy/releases/download/x',
      ),
      notes: Uri.parse(_notes),
    );

    test('the App Store builds open the page Apple gave', () {
      for (final channel in [DistChannel.appstore, DistChannel.macappstore]) {
        final action = updateActionFor(channel, update);
        expect(action.route, UpdateRoute.appStore);
        expect(action.open, [update.page]);
        expect(action.command, isNull);
      }
    });

    test('the .apk build offers its APKs to choose from', () {
      final apks = {
        'arm64-v8a': Uri.parse('$_download/app-arm64-v8a-release.apk'),
        'x86_64': Uri.parse('$_download/app-x86_64-release.apk'),
      };
      final action = updateActionFor(
        DistChannel.apk,
        UpdateAvailable(
          version: update.version,
          page: update.page,
          notes: update.notes,
          apks: apks,
        ),
      );
      expect(action.apks, apks);
      expect(updateActionFor(DistChannel.dmg, update).apks, isEmpty);
    });

    test('the .apk, .dmg and Windows installer download, with the notes', () {
      for (final channel in [
        DistChannel.apk,
        DistChannel.dmg,
        DistChannel.windows,
      ]) {
        final action = updateActionFor(channel, update);
        expect(action.route, UpdateRoute.download, reason: '$channel');
        expect(action.open, [update.page]);
        expect(action.notes, update.notes);
        expect(action.command, isNull);
      }
    });

    // SET-51.10 (owner, 2026-11-27, A): the command names the file just
    // downloaded, the bundle named for its version; a fixed name installed
    // the first download again where it was still in the folder.
    test('the .flatpak bundle downloads, then shows the command that '
        'installs that version\'s bundle', () {
      final action = updateActionFor(DistChannel.flatpak, update);
      expect(action.route, UpdateRoute.flatpakBundle);
      expect(action.open, [update.page]);
      expect(action.notes, update.notes);
      expect(
        action.command,
        'flatpak install --user io.github.asingingbird.buddy-1.2.0.flatpak',
      );
      final beta = UpdateAvailable(
        version: SemVer.tryParse('2.0.0-beta.1')!,
        page: update.page,
      );
      expect(
        updateActionFor(DistChannel.flatpak, beta).command,
        'flatpak install --user io.github.asingingbird.buddy-2.0.0-beta.1.flatpak',
      );
    });

    test('the release builds, uploads and publishes the bundle under the '
        'name the command installs', () {
      // The name the release gives it, with its build name, against the
      // name Buddy builds from the version latest.json gives.
      final workflow = File('.github/workflows/release.yml').readAsStringSync();
      const name = r'${{ needs.version.outputs.build-name }}';
      expect(workflow, contains('linux/packaging/build_flatpak.sh "$name"'));
      expect(
        workflow,
        contains(
          'path: build/linux/flatpak/io.github.asingingbird.buddy-$name.flatpak',
        ),
      );
      expect(
        workflow,
        contains('dist/flatpak/io.github.asingingbird.buddy-$name.flatpak \\'),
      );
      expect(workflow, isNot(contains('io.github.asingingbird.buddy.flatpak')));
      final script = File(
        'linux/packaging/build_flatpak.sh',
      ).readAsStringSync();
      expect(script, contains(r'bundle="$out/$APP_ID-$version.flatpak"'));
      expect(script, isNot(contains(r'$APP_ID.flatpak')));
      final package = File('linux/packaging/package.sh').readAsStringSync();
      expect(package, contains(r'"$HERE/build_flatpak.sh" "$build_name"'));
      expect(
        package,
        contains(r"linux/packaging/build_flatpak.sh '$build_name'"),
      );
      expect(
        package,
        contains(r'"$ROOT/build/linux/flatpak/$APP_ID-$build_name.flatpak"'),
      );
      expect(
        updateActionFor(
          DistChannel.flatpak,
          UpdateAvailable(
            version: SemVer.tryParse('1.4.0')!,
            page: update.page,
          ),
        ).command,
        'flatpak install --user ${flatpakBundleName(SemVer.tryParse('1.4.0')!)}',
      );
      expect(
        flatpakBundleName(SemVer.tryParse('1.4.0')!),
        'io.github.asingingbird.buddy-1.4.0.flatpak',
      );
    });

    test('the .deb: the apt command to copy, the notes, and no download', () {
      final action = updateActionFor(DistChannel.deb, update);
      expect(action.route, UpdateRoute.apt);
      expect(action.open, isEmpty);
      expect(action.notes, update.notes);
      // Buddy alone, not every package apt has (owner, 2026-11-30,
      // SET-57.14 A, note: "the update command should only upgrade buddy,
      // "sudo apt upgrade" would upgrade all packages"), by the .deb's own
      // package name.
      expect(
        action.command,
        'sudo apt update && sudo apt install --only-upgrade buddy',
      );
      expect(action.command, isNot(contains('apt upgrade')));
      expect(
        File('linux/packaging/debian/control.in').readAsLinesSync(),
        contains('Package: buddy'),
      );
    });

    test('a store\'s channel has no way here: its row opens the store', () {
      for (final channel in [
        DistChannel.play,
        DistChannel.msstore,
        DistChannel.flathub,
      ]) {
        expect(() => updateActionFor(channel, update), throwsArgumentError);
      }
    });
  });
}
