import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The website's install guides, one per platform (owner, 2026-12-01: "have
// we got every platform's doc ready in this repo?", then "yes, write the four
// guides now"). No platform is released yet, so every guide opens with the
// same Coming soon note while the Platforms table says Coming soon ("it's
// ok we mark all as "coming soon""). docs/RELEASE.md §8's release step sets
// each platform a release ships to Available and replaces its note with a
// link to where to get Buddy (owner, 2026-12-01, SITE-PLATFORMS A), and the
// Platforms table's tests hold a guide to its row; a release that first
// marks a store platform Available is published only once the stores have
// approved it (owner, 2026-12-01, BD2-SITE-PLATFORMS B) and its held
// listings, released first, show (owner, 2026-12-01, SE3-APPSTORE-DELAY
// C). What each guide
// says a device needs, and what Buddy asks it for, is read here from the
// build and platform files, so raising a minimum or declaring a new
// permission fails here until the guide says so.

/// Each platform's guide file name, with its name in the Platforms table
/// and the site's navigation, in English and in Chinese.
const _platforms = {
  'linux': ('Linux', 'Linux'),
  'macos': ('macOS', 'macOS'),
  'windows': ('Windows', 'Windows'),
  'android': ('Android', 'Android'),
  'ios': ('iPhone and iPad', 'iPhone 和 iPad'),
};

/// The platforms whose guides this change wrote, each with the same sections.
const _newGuides = ['macos', 'windows', 'android', 'ios'];

const _languages = ['en', 'zh'];

/// The note each guide opens with while its platform has no release: one
/// text on every page, so a release step can find and replace it.
const _comingSoon = {
  'en':
      '!!! note "Coming soon"\n'
      "    Buddy isn't released for this platform yet. When it is, this page "
      'will\n'
      '    link to where to get it. Until then, the places this page names '
      "don't\n"
      '    have Buddy yet.\n',
  'zh':
      '!!! note "即将推出"\n'
      '    Buddy 尚未在这个平台上发布。发布后，本页会提供获取它的链接；在此之前，本页提到的'
      '获取渠道还没有 Buddy。\n',
};

/// The status a platform without a release has in the Platforms table.
const _status = {'en': 'Coming soon', 'zh': '即将推出'};

/// The status docs/RELEASE.md §8 gives a platform with its first release.
const _available = {'en': 'Available', 'zh': '已发布'};

/// A Markdown link to a web page: where to get Buddy, once released.
final _webLink = RegExp(r'\]\(https://[^)\s]+\)|<https://[^>\s]+>');

/// [text]'s opening, between its `# ` title and its first `## ` section:
/// where the Coming soon note stands until the platform's first release.
String _opening(String text) {
  final start = text.indexOf('\n') + 1;
  final end = text.indexOf('\n## ', start);
  return text.substring(start, end < 0 ? text.length : end);
}

/// The sections of each new guide, as their headings start.
const _sections = {
  'en': [
    'Requirements',
    'First launch and permissions',
    'Updates',
    'Uninstall',
    'After installing',
  ],
  'zh': ['系统要求', '首次打开与权限', '更新', '卸载', '安装之后'],
};

String _read(String path) => File(path).readAsStringSync();

/// [text] with every run of white space one space, so a phrase is found
/// however the page wraps it.
String _fold(String text) => text.replaceAll(RegExp(r'\s+'), ' ');

String _guidePath(String language, String platform) =>
    'website/content/$language/install/$platform.md';

String _guide(String language, String platform) =>
    _read(_guidePath(language, platform));

/// The `## <heading>` section of [text] whose heading starts with [heading],
/// up to the next `## `, folded.
String _section(String text, String heading) {
  final start = RegExp(
    '^## ${RegExp.escape(heading)}(?: \\{ #[a-z-]+ \\})?\$',
    multiLine: true,
  ).firstMatch(text);
  expect(start, isNotNull, reason: '## $heading');
  final end = text.indexOf('\n## ', start!.end);
  return _fold(text.substring(start.end, end < 0 ? text.length : end));
}

/// The Platforms table (install/other.md) of [language]: one row per line,
/// its cells trimmed; the header and the rule are left out.
List<List<String>> _tableRows(String language) {
  final text = _read('website/content/$language/install/other.md');
  final table = text.substring(0, text.indexOf('\n## '));
  return [
    for (final line in table.split('\n'))
      if (line.startsWith('|'))
        [
          for (final cell in line.split('|').skip(1).toList()..removeLast())
            cell.trim(),
        ],
  ].skip(2).toList();
}

/// The table's row for [platform], by the guide its first cell links.
List<String> _row(String language, String platform) {
  final rows = [
    for (final row in _tableRows(language))
      if (row.first.endsWith('($platform.md)')) row,
  ];
  expect(rows, hasLength(1), reason: '$language: $platform');
  return rows.single;
}

/// The app's [key] in [language], with each placeholder as the guides give
/// it (a version is always 1.2.0 in them).
String _l10n(String language, String key) {
  final arb =
      jsonDecode(_read('lib/l10n/app_$language.arb')) as Map<String, dynamic>;
  final value = arb[key];
  expect(value, isA<String>(), reason: '$language: $key');
  return (value as String).replaceAll('{version}', '1.2.0');
}

/// `"KEY" = "text";` lines of an InfoPlist.strings file.
Map<String, String> _plistStrings(String path) => {
  for (final m in RegExp(
    r'^"(\w+)" = "(.*)";$',
    multiLine: true,
  ).allMatches(_read(path)))
    m[1]!: m[2]!,
};

/// The `NS…UsageDescription` keys an Info.plist declares.
Set<String> _usageKeys(String path) => {
  for (final m in RegExp(
    r'<key>(NS\w+UsageDescription)</key>',
  ).allMatches(_read(path)))
    m[1]!,
};

/// The one value [pattern]'s first group takes in [text]; every match must
/// agree, and there must be one.
String _single(String text, RegExp pattern, String what) {
  final values = {for (final m in pattern.allMatches(text)) m[1]!};
  expect(values, hasLength(1), reason: what);
  return values.single;
}

/// Android's name for each API level a minimum could be.
const _androidVersions = {
  21: '5.0',
  22: '5.1',
  23: '6.0',
  24: '7.0',
  25: '7.1',
  26: '8.0',
  27: '8.1',
  28: '9',
  29: '10',
  30: '11',
  31: '12',
  32: '12L',
  33: '13',
  34: '14',
  35: '15',
  36: '16',
};

/// macOS's name for each major version a minimum could be.
const _macosNames = {
  11: 'Big Sur',
  12: 'Monterey',
  13: 'Ventura',
  14: 'Sonoma',
  15: 'Sequoia',
  26: 'Tahoe',
};

/// Windows 10's version for each build a minimum could be.
const _windows10Versions = {
  17134: '1803',
  17763: '1809',
  18362: '1903',
  18363: '1909',
  19041: '2004',
  19042: '20H2',
  19043: '21H1',
  19044: '21H2',
  19045: '22H2',
};

/// Flutter's own file, relative to the SDK, that sets
/// `flutter.minSdkVersion`.
const _flutterExtension =
    'packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt';

/// Flutter's FlutterExtension.kt in the SDK running the tests, or null.
File? _flutterExtensionFile() {
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root == null || root.isEmpty) return null;
  final file = File('$root/$_flutterExtension');
  return file.existsSync() ? file : null;
}

/// The Android API level android/app/build.gradle.kts asks for: its own
/// number, or the Flutter SDK's default when it takes that.
int _androidMinSdk() {
  final value = _single(
    _read('android/app/build.gradle.kts'),
    RegExp(r'^\s*minSdk\s*=\s*(\S+)\s*$', multiLine: true),
    'minSdk in android/app/build.gradle.kts',
  );
  final literal = int.tryParse(value);
  if (literal != null) return literal;
  expect(value, 'flutter.minSdkVersion');
  return int.parse(
    _single(
      _flutterExtensionFile()!.readAsStringSync(),
      RegExp(r'\bval\s+minSdkVersion\s*:\s*Int\s*=\s*(\d+)'),
      'minSdkVersion in $_flutterExtension',
    ),
  );
}

/// The anchor MkDocs gives a `## ` heading: its own `{ #anchor }`, else its
/// words in lower case joined by hyphens.
String _anchor(String heading) {
  final own = RegExp(r' \{ #([a-z-]+) \}$').firstMatch(heading);
  if (own != null) return own[1]!;
  return heading
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9 -]'), '')
      .trim()
      .replaceAll(RegExp(r'\s+'), '-');
}

/// The anchors of [text]'s `## ` headings, in order.
List<String> _anchors(String text) => [
  for (final m in RegExp(r'^## (.+)$', multiLine: true).allMatches(text))
    _anchor(m[1]!),
];

void main() {
  group('every platform has a guide', () {
    test('in English and Chinese, in the site navigation', () {
      final mkdocs = _read('website/mkdocs.yml');
      final install = RegExp(
        r'^  - Install:\n((?:      - .*\n)+)',
        multiLine: true,
      ).firstMatch(mkdocs);
      expect(install, isNotNull, reason: 'the nav has an Install section');
      expect(install![1], '''
      - Linux: install/linux.md
      - macOS: install/macos.md
      - Windows: install/windows.md
      - Android: install/android.md
      - iPhone and iPad: install/ios.md
      - Platforms: install/other.md
''');
      for (final MapEntry(key: platform, value: (en, zh))
          in _platforms.entries) {
        for (final language in _languages) {
          expect(
            File(_guidePath(language, platform)).existsSync(),
            isTrue,
            reason: _guidePath(language, platform),
          );
        }
        expect(mkdocs, contains('            $en: $zh\n'), reason: platform);
      }
      expect(mkdocs, contains('            Platforms: 平台\n'));
      expect(mkdocs, isNot(contains('Other platforms')));
    });

    test('each new guide has the same sections in both languages', () {
      for (final platform in _newGuides) {
        for (final language in _languages) {
          final text = _guide(language, platform);
          final headings = [
            for (final m in RegExp(
              r'^## (.+?)(?: \{ #[a-z-]+ \})?$',
              multiLine: true,
            ).allMatches(text))
              m[1]!,
          ];
          for (final section in _sections[language]!) {
            expect(headings, contains(section), reason: '$language $platform');
          }
        }
        // The Chinese headings keep the English anchors, so a link to a
        // section works in both languages.
        expect(
          _anchors(_guide('zh', platform)),
          _anchors(_guide('en', platform)),
          reason: platform,
        );
      }
    });
  });

  group('the Platforms table', () {
    test('names each platform once, with a link to its guide', () {
      for (final language in _languages) {
        final rows = _tableRows(language);
        expect(rows, hasLength(_platforms.length), reason: language);
        for (final MapEntry(key: platform, value: (en, zh))
            in _platforms.entries) {
          final name = language == 'en' ? en : zh;
          final row = _row(language, platform);
          expect(row.first, '[$name]($platform.md)', reason: language);
          expect(row, hasLength(3), reason: '$language: $platform');
        }
      }
    });

    test('every guide carries the Coming soon note while its row says '
        'Coming soon, and links where to get Buddy once it says Available', () {
      for (final language in _languages) {
        final note = _comingSoon[language]!;
        final heading = note.substring(0, note.indexOf('\n'));
        var released = 0;
        for (final platform in _platforms.keys) {
          final text = _guide(language, platform);
          final status = _row(language, platform)[1];
          // Coming soon until the platform's first release, then Available
          // (docs/RELEASE.md §8).
          expect(
            status,
            anyOf(_status[language], _available[language]),
            reason: '$language $platform',
          );
          final soon = status == _status[language];
          if (!soon) released++;
          // The one text, right under the page's title, or none at all.
          expect(
            RegExp('^# [^\\n]+\\n\\n${RegExp.escape(note)}\\n').hasMatch(text),
            soon,
            reason: '$language $platform: the row says $status',
          );
          expect(
            heading.allMatches(text).length,
            soon ? 1 : 0,
            reason: '$language $platform: one Coming soon note',
          );
          // Released, the note's place names where to get Buddy: its store
          // listing, or the release page for a download.
          if (!soon) {
            expect(
              _opening(text),
              contains(_webLink),
              reason: '$language $platform: the row says $status',
            );
          }
        }
        // The sentence over the table says so while nothing is released,
        // and only then.
        final intro = _fold(
          _read('website/content/$language/install/other.md').split('\n|')[0],
        );
        final nothingReleased = language == 'en'
            ? 'No platform is released yet'
            : '目前还没有任何平台发布';
        if (released == 0) {
          expect(
            intro,
            contains(
              language == 'en'
                  ? '$nothingReleased: each platform\'s guide '
                        'says where to get Buddy once it is.'
                  : '$nothingReleased；各平台的指南会说明发布后从哪里获取 Buddy。',
            ),
            reason: language,
          );
        } else {
          expect(intro, isNot(contains(nothingReleased)), reason: language);
        }
      }
    });

    test('docs/RELEASE.md §8 has the release step that marks a platform '
        'Available', () {
      final release = _read('docs/RELEASE.md');
      final start = release.indexOf('\n## 8. Publishing\n');
      expect(start, isNot(-1));
      final publishing = _fold(
        release.substring(start, release.indexOf('\n## 9. ', start)),
      );
      for (final language in _languages) {
        final note = _comingSoon[language]!;
        expect(
          publishing,
          contains('`${note.substring(0, note.indexOf('\n'))}`'),
          reason: language,
        );
      }
      // The statuses in the table's own words, as this file checks them.
      final soon = '${_status['en']} (${_status['zh']})';
      final available = '${_available['en']} (${_available['zh']})';
      for (final words in [
        'its row in the Platforms table (`install/other.md`) says $soon.',
        'before tagging (§2), in both languages, for each platform the '
            'release ships whose row still says ${_status['en']}: set its '
            'row to $available, keeping its guide\'s link, and replace its '
            'guide\'s note with a link to where to get Buddy',
        'also replace the sentence over the table that says no platform is '
            'released yet.',
        '`test/install_guides_test.dart` fails',
        'SITE-PLATFORMS A',
      ]) {
        expect(publishing, contains(words));
      }
    });

    // The site goes up when the release is published (docs.yml), and a
    // store's listing only once the store has approved Buddy, so the
    // release that first marks a store platform Available waits for the
    // stores (owner, 2026-12-01, BD2-SITE-PLATFORMS B). The App Store's
    // page can take up to a day to show once released, so every held
    // listing is released first and the release published once each
    // one's page shows: one rule for all three stores (owner, 2026-12-01,
    // SE3-APPSTORE-DELAY C).
    test('docs/RELEASE.md publishes the release that first marks a store '
        'platform Available only once the stores have approved it and the '
        'held listings, released first, show', () {
      final release = _read('docs/RELEASE.md');
      String section(String from, String to) {
        final start = release.indexOf(from);
        expect(start, isNot(-1), reason: from);
        final end = release.indexOf(to, start + from.length);
        expect(end, isNot(-1), reason: to);
        return _fold(release.substring(start, end));
      }

      final publishing = section('\n## 8. Publishing\n', '\n## 9. ');
      final available = _available['en']!;
      for (final words in [
        'When a release marks a store platform $available for the first '
            'time, set that store to hold the approved build (the App '
            'Store\'s "Manually release this version", Google Play\'s '
            'managed publishing, Partner Center\'s "Don\'t publish this '
            'submission until I select Publish now"). Once each such store '
            'has approved it, release every held listing first (the App '
            'Store, Google Play, the Microsoft Store), and publish the '
            'release, which puts up the site and the downloads, once each '
            'one\'s page shows. One rule for all three stores: the site '
            'never links a listing that isn\'t live. Cost: that one '
            'release\'s site and downloads wait for the slowest store '
            'review, then for the App Store\'s page, and a refused build '
            'holds the release until a fixed one passes; later releases '
            'don\'t wait (owner, 2026-12-01, BD2-SITE-PLATFORMS B and '
            'SE3-APPSTORE-DELAY C).',
        // How each store releases its held listing, and how long its page
        // takes to show, in the stores' own words and linked.
        'Release each held listing in its store: App Store Connect\'s '
            '**Release This Version**, Play Console\'s Publishing overview '
            '→ **Publish changes**, Partner Center\'s **Publish now**.',
        'The wait is the App Store\'s: "After manually releasing your app '
            'version, it may take up to 24 hours for it to appear on the '
            'App Store" ([Select an App Store version release '
            'option](https://developer.apple.com/help/app-store-connect/'
            'manage-your-apps-availability/'
            'select-an-app-store-version-release-option/)).',
        'Microsoft says "customers will be able to see the app\'s listing '
            'within 15 minutes", on average, depending on their location '
            '([The app certification process for MSIX '
            'app](https://learn.microsoft.com/en-us/windows/apps/publish/'
            'publish-your-app/msix/app-certification-process)),',
        'Play publishes held changes "within a few minutes" (answer '
            '9859654, below).',
        'So Google Play\'s and the Microsoft Store\'s pages go live '
            'minutes before the site, which links neither until then.',
        // Single-repo release: downloads and Docs publish live together.
        'Publishing the release means publishing the release in '
            '`asingingbird/buddy`, which carries the downloads and triggers '
            'the Docs workflow to publish the site.',
        // Play holds only an app it already has out.
        'Google Play offers managed publishing only for an app that is '
            'already available, not its first publication',
        'answer/9859654',
        'If Play still doesn\'t offer it, Buddy\'s first production release '
            'goes live on Play once approved, ahead of the site, which '
            'still links nothing that isn\'t live.',
      ]) {
        expect(publishing, contains(words));
      }
      // One rule, not two: the listings are no longer released as the
      // release is published.
      expect(publishing, isNot(contains('at the same time')));

      // The platforms it names as coming from a store are the ones whose
      // guide names a store, each with its store; the others have none and
      // go up with the release.
      const lead = 'The store platforms are ';
      const none =
          ' have no store: nothing holds them, and their downloads '
          'go up with the site when the release is published.';
      final names = publishing.substring(
        publishing.indexOf(lead) + lead.length,
        publishing.indexOf(none),
      );
      expect(names, contains('; '));
      final [stored, unstored] = names.split('; ');
      final store = RegExp('App Store|Google Play|Microsoft Store');
      for (final MapEntry(key: platform, value: (name, _))
          in _platforms.entries) {
        final named = store.firstMatch(_guide('en', platform))?[0];
        final escaped = RegExp.escape(name);
        if (named == null) {
          expect(unstored, contains(name), reason: platform);
          expect(stored, isNot(contains(name)), reason: platform);
        } else {
          expect(
            stored,
            contains(RegExp('$escaped \\((the )?${RegExp.escape(named)}')),
            reason: platform,
          );
          expect(unstored, isNot(contains(name)), reason: platform);
        }
      }

      // §2, where the step's commit is tagged, and the checklist before
      // tagging say so too, in the same order.
      expect(
        section('\n## 2. Version and tag policy\n', '\n## 3. '),
        contains(
          'If that platform comes from a store, release its held listing '
          'first, once the store has approved it, and publish the release '
          'only once the listing\'s page shows (§8).',
        ),
      );
      expect(
        section('Checklist before you tag:', '\n### 3.1 '),
        contains(
          '- [ ] If this release marks a store platform $available for the '
          'first time (§8), hold its approved build in that store when you '
          'submit it; once each such store has approved it, release the '
          'held listings first, and publish the release only once each '
          'one\'s page shows.',
        ),
      );
    });
  });

  group('the requirements match the build files', () {
    /// [en] and [zh] in [platform]'s guides (the Requirements section of a
    /// new guide, the whole Linux guide) and in its Platforms row.
    void says(
      String platform, {
      required List<String> en,
      required List<String> zh,
      required List<String> rowEn,
      required List<String> rowZh,
    }) {
      for (final (language, words, rowWords) in [
        ('en', en, rowEn),
        ('zh', zh, rowZh),
      ]) {
        final text = _guide(language, platform);
        final requirements = platform == 'linux'
            ? _fold(text)
            : _section(text, _sections[language]!.first);
        for (final word in words) {
          expect(requirements, contains(word), reason: '$language $platform');
        }
        final row = _row(language, platform)[2];
        for (final word in rowWords) {
          expect(row, contains(word), reason: '$language $platform row');
        }
      }
    }

    test(
      'Android: the minimum API level',
      () {
        final minSdk = _androidMinSdk();
        final version = _androidVersions[minSdk];
        expect(
          version,
          isNotNull,
          reason: 'API $minSdk: add its Android version to _androidVersions',
        );
        says(
          'android',
          en: ['Android $version or newer.'],
          zh: ['Android $version 或更高版本。'],
          rowEn: ['Android $version or newer'],
          rowZh: ['Android $version 或更高版本'],
        );
      },
      skip: _flutterExtensionFile() == null
          ? 'Flutter SDK has no $_flutterExtension (FLUTTER_ROOT is '
                '${Platform.environment['FLUTTER_ROOT'] ?? 'unset'}): '
                'nothing to compare with'
          : null,
    );

    test('iOS and iPadOS: the deployment target and the devices', () {
      final podfile = _single(
        _read('ios/Podfile'),
        RegExp(r"^platform :ios, '([\d.]+)'$", multiLine: true),
        'ios/Podfile platform',
      );
      final project = _read('ios/Runner.xcodeproj/project.pbxproj');
      final target = _single(
        project,
        RegExp(r'IPHONEOS_DEPLOYMENT_TARGET = ([\d.]+);'),
        'IPHONEOS_DEPLOYMENT_TARGET',
      );
      expect(target, podfile, reason: 'ios/Podfile and the Xcode project');
      // 1 is iPhone, 2 iPad: the guide names both.
      expect(
        _single(
          project,
          RegExp(r'TARGETED_DEVICE_FAMILY = "?([\d,]+)"?;'),
          'TARGETED_DEVICE_FAMILY',
        ),
        '1,2',
        reason: 'the guide is for iPhone and iPad',
      );
      says(
        'ios',
        en: ['An iPhone or iPad with iOS or iPadOS $target or newer.'],
        zh: ['运行 iOS 或 iPadOS $target 或更高版本的 iPhone 或 iPad。'],
        rowEn: ['iOS or iPadOS $target or newer'],
        rowZh: ['iOS 或 iPadOS $target 或更高版本'],
      );
    });

    test('macOS: the deployment target, and Apple silicon only', () {
      final podfile = _single(
        _read('macos/Podfile'),
        RegExp(r"^platform :osx, '([\d.]+)'$", multiLine: true),
        'macos/Podfile platform',
      );
      final target = _single(
        _read('macos/Runner.xcodeproj/project.pbxproj'),
        RegExp(r'MACOSX_DEPLOYMENT_TARGET = ([\d.]+);'),
        'MACOSX_DEPLOYMENT_TARGET',
      );
      expect(target, podfile, reason: 'macos/Podfile and the Xcode project');
      final parts = target.split('.').map(int.parse).toList();
      final number = parts.skip(1).every((p) => p == 0)
          ? '${parts.first}'
          : target;
      final name = _macosNames[parts.first];
      expect(name, isNotNull, reason: 'add macOS ${parts.first}\'s name');
      // Each build configuration builds arm64 alone.
      for (final config in ['Debug', 'Release']) {
        expect(
          _single(
            _read('macos/Runner/Configs/$config.xcconfig'),
            RegExp(r'^ARCHS = (.+)$', multiLine: true),
            'ARCHS in $config.xcconfig',
          ).trim(),
          'arm64',
          reason: 'the guide says Intel Macs are not supported',
        );
      }
      says(
        'macos',
        en: [
          'A Mac with Apple silicon. Macs with an Intel processor aren\'t '
              'supported.',
          'macOS $number $name or newer.',
        ],
        zh: [
          '搭载 Apple 芯片的 Mac。不支持搭载 Intel 处理器的 Mac。',
          'macOS $number $name 或更高版本。',
        ],
        rowEn: ['Macs with Apple silicon', 'macOS $number $name or newer'],
        rowZh: ['搭载 Apple 芯片的 Mac', 'macOS $number $name 或更高版本'],
      );
    });

    test('Windows: the package\'s minimum version and architecture', () {
      final manifest = _read('windows/packaging/msix/AppxManifest.xml');
      final minimum = _single(
        manifest,
        RegExp(r'MinVersion="(10\.0\.\d+\.\d+)"'),
        'MinVersion',
      );
      final build = int.parse(minimum.split('.')[2]);
      final version = _windows10Versions[build];
      expect(
        version,
        isNotNull,
        reason:
            'build $build: add its Windows 10 version to '
            '_windows10Versions (Windows 11 needs the guide reworded)',
      );
      expect(
        _single(
          manifest,
          RegExp(r'ProcessorArchitecture="(\w+)"'),
          'ProcessorArchitecture',
        ),
        'x64',
        reason: 'the guide says a 64-bit Intel or AMD PC',
      );
      says(
        'windows',
        en: [
          'Windows 10 version $version or newer, Windows 11 included.',
          'A 64-bit Intel or AMD PC (x64).',
        ],
        zh: [
          'Windows 10 $version 版或更高版本，包括 Windows 11。',
          '64 位 Intel 或 AMD 电脑（x64）。',
        ],
        rowEn: ['Windows 10 version $version or newer', '64-bit (x64)'],
        rowZh: ['Windows 10 $version 版或更高版本', '64 位（x64）'],
      );
    });

    test('Linux: 64-bit Intel and AMD only', () {
      // The release builds one Linux bundle, for x64.
      expect(
        {
          for (final m in RegExp(
            r'artifact: buddy-linux-(\S+)',
          ).allMatches(_read('.github/workflows/release.yml')))
            m[1]!,
        },
        {'x64'},
      );
      says(
        'linux',
        en: ['64-bit Intel and AMD computers (x86-64)'],
        zh: ['64 位 Intel 和 AMD 电脑（x86-64）'],
        rowEn: ['64-bit Intel and AMD PCs (x86-64)'],
        rowZh: ['64 位 Intel 和 AMD 电脑（x86-64）'],
      );
    });
  });

  group('the permissions match the platform files', () {
    test('iOS and macOS: every usage description, as the system shows it', () {
      for (final (platform, folder) in [('ios', 'ios'), ('macos', 'macos')]) {
        final keys = _usageKeys('$folder/Runner/Info.plist');
        expect(keys, isNotEmpty, reason: folder);
        for (final (language, lproj) in [('en', 'en'), ('zh', 'zh-Hans')]) {
          final strings = _plistStrings(
            '$folder/Runner/$lproj.lproj/InfoPlist.strings',
          );
          expect(strings.keys.toSet(), keys, reason: '$folder $lproj');
          final permissions = _section(
            _guide(language, platform),
            _sections[language]![1],
          );
          for (final key in keys) {
            final quoted = language == 'en'
                ? '*${strings[key]}*'
                : '“${strings[key]}”';
            expect(permissions, contains(quoted), reason: '$platform $key');
          }
        }
      }
      // Neither Mac build may use a camera, which the macOS guide says.
      for (final file in ['Release', 'DebugProfile']) {
        expect(
          _read('macos/Runner/$file.entitlements'),
          isNot(contains('device.camera')),
          reason: 'the macOS guide says a Mac has no Camera',
        );
      }
    });

    test('macOS: every entitlement of the release build', () {
      final entitlements = _read('macos/Runner/Release.entitlements');
      // Each entitlement and the words its guide gives it.
      const said = {
        'com.apple.security.app-sandbox': ('App Sandbox', 'App 沙盒'),
        'com.apple.security.network.client': (
          '| Network (outgoing only) |',
          '| 网络（仅限向外连接） |',
        ),
        'com.apple.security.device.audio-input': (
          '| Microphone, once you allow it |',
          '| 麦克风（经你允许后） |',
        ),
        'com.apple.security.files.user-selected.read-write': (
          '| The files you choose |',
          '| 你选择的文件 |',
        ),
        'keychain-access-groups': ('| Your keychain |', '| 你的钥匙串 |'),
      };
      final keys = {
        for (final m in RegExp(r'<key>([^<]+)</key>').allMatches(entitlements))
          m[1]!,
      };
      expect(
        keys.difference(said.keys.toSet()),
        isEmpty,
        reason: 'say in the macOS guide what a new entitlement gives Buddy',
      );
      for (final key in keys) {
        final (en, zh) = said[key]!;
        expect(_guide('en', 'macos'), contains(en), reason: key);
        expect(_guide('zh', 'macos'), contains(zh), reason: key);
      }
    });

    test('Android: every permission in the manifest', () {
      final manifest = _read('android/app/src/main/AndroidManifest.xml');
      // Each permission and the words the guide gives it.
      const said = {
        'INTERNET': ('internet access', '联网'),
        'RECORD_AUDIO': (
          'Android asks to let Buddy record audio',
          '允许 Buddy 录音',
        ),
        'POST_NOTIFICATIONS': (
          'Android asks to let Buddy show notifications',
          '是否允许 Buddy 显示通知',
        ),
        'WRITE_EXTERNAL_STORAGE': (
          'On Android 9 or older, Android asks once for access to your '
              "device's storage",
          '在 Android 9 或更低版本上，第一次保存时 Android 会请求一次设备存储权限',
        ),
        'FOREGROUND_SERVICE': (
          'running in the background while it finishes a reply or a picture',
          '在后台继续完成回复或图片',
        ),
        'FOREGROUND_SERVICE_DATA_SYNC': (
          'running in the background while it finishes a reply or a picture',
          '在后台继续完成回复或图片',
        ),
        'WAKE_LOCK': (
          'running in the background while it finishes a reply or a picture',
          '在后台继续完成回复或图片',
        ),
      };
      final permissions = {
        for (final m in RegExp(
          r'<uses-permission[^>]*android:name="android\.permission\.(\w+)"',
        ).allMatches(manifest))
          m[1]!,
      };
      expect(
        permissions.difference(said.keys.toSet()),
        isEmpty,
        reason: 'say in the Android guide when a new permission is asked',
      );
      final en = _section(_guide('en', 'android'), _sections['en']![1]);
      final zh = _section(_guide('zh', 'android'), _sections['zh']![1]);
      for (final permission in permissions) {
        final (wordsEn, wordsZh) = said[permission]!;
        expect(en, contains(wordsEn), reason: permission);
        expect(zh, contains(wordsZh), reason: permission);
      }
      // The guide says Buddy asks for no camera: it declares none.
      expect(permissions, isNot(contains('CAMERA')));
      // The notification it names, in both languages.
      String title(String folder) =>
          RegExp(
            r'<string name="stream_background_title">([^<]+)</string>',
          ).firstMatch(
            _read('android/app/src/main/res/$folder/stream_background.xml'),
          )![1]!;
      expect(en, contains('*${title('values')}*'));
      expect(zh, contains('“${title('values-zh')}”'));
    });

    test('Windows: every capability and file type of the package', () {
      final manifest = _read('windows/packaging/msix/AppxManifest.xml');
      const said = {
        'runFullTrust': ('Buddy is a desktop app', 'Buddy 是桌面应用'),
        'microphone': (
          "Windows' microphone privacy settings",
          'Windows 的麦克风隐私设置',
        ),
      };
      final capabilities = {
        for (final m in RegExp(
          r'<(?:\w+:)?(?:Device)?Capability Name="(\w+)"',
        ).allMatches(manifest))
          m[1]!,
      };
      expect(
        capabilities.difference(said.keys.toSet()),
        isEmpty,
        reason: 'say in the Windows guide what a new capability lets Buddy do',
      );
      final types = {
        for (final m in RegExp(
          r'<uap:FileType>([^<]+)</uap:FileType>',
        ).allMatches(manifest))
          m[1]!,
      };
      expect(types, isNotEmpty);
      for (final language in _languages) {
        final permissions = _section(
          _guide(language, 'windows'),
          _sections[language]![1],
        );
        for (final capability in capabilities) {
          final (en, zh) = said[capability]!;
          expect(
            permissions,
            contains(language == 'en' ? en : zh),
            reason: capability,
          );
        }
        for (final type in types) {
          expect(permissions, contains('`$type`'), reason: '$language $type');
        }
      }
    });
  });

  test('the guides use the app\'s own names', () {
    const names = {
      'android': [
        'aboutUpdateGooglePlayKeeps',
        'aboutUpdateAvailable',
        'aboutUpdateDownload',
        'aboutUpdateApkTitle',
        'aboutUpdateApkBest',
        'aboutUpdateApkUnsupported',
        'aboutUpdateApkCantReplace',
        'aboutUpdateApkArm64',
        'aboutUpdateApkArm32',
        'aboutUpdateApkX64',
        'aboutUpdateReleaseNotes',
        'settingsBackup',
        'voiceMicPermissionDenied',
        'drawSaveToDevice',
        'chatAttachCamera',
        'chatAttachPhoto',
        'ocrActionTakePhoto',
      ],
      'ios': [
        'aboutCheckForUpdatesApple',
        'aboutUpdateUpToDate',
        'aboutUpdateAvailable',
        'aboutUpdateOpenAppStore',
        'settingsBackup',
        'voiceMicPermissionDenied',
        'translateImagePermissionDenied',
        'imageSaveFailed',
        'chatAttachCamera',
        'chatAttachPhoto',
        'ocrActionTakePhoto',
        'ocrActionChooseImage',
        'drawAddReference',
        'drawSaveToDevice',
      ],
      'macos': [
        'aboutCheckForUpdatesWebsite',
        'aboutUpdateAvailable',
        'aboutUpdateDownload',
        'aboutUpdateReleaseNotes',
        'voiceMicPermissionDenied',
      ],
      'windows': ['aboutUpdateMicrosoftStoreKeeps'],
    };
    for (final language in _languages) {
      final settings = _l10n(language, 'settingsTitle');
      final about = _l10n(language, 'settingsAbout');
      final deleteAll = _l10n(language, 'aboutDeleteAll');
      final checkForUpdates = _l10n(language, 'aboutCheckForUpdates');
      for (final platform in _newGuides) {
        final text = _fold(_guide(language, platform));
        for (final key in names[platform]!) {
          expect(
            text,
            contains(_l10n(language, key)),
            reason: '$language $platform: $key',
          );
        }
        // Updates: Check for updates in Settings → About.
        final updates = _section(
          _guide(language, platform),
          _sections[language]![2],
        );
        expect(updates, contains('**$checkForUpdates**'), reason: platform);
        expect(
          updates,
          contains('$settings → $about'),
          reason: '$language $platform',
        );
        // Uninstall: Delete all data first, and the data section, not a copy.
        final uninstall = _section(
          _guide(language, platform),
          _sections[language]![3],
        );
        expect(
          uninstall,
          contains('**$settings → $about → $deleteAll**'),
          reason: '$language $platform',
        );
        expect(
          uninstall,
          contains('(other.md#data-location-and-removal)'),
          reason: '$language $platform',
        );
      }
    }
  });

  test('the Android guide says Google Play and the APK can\'t replace each '
      'other, in RELEASE.md §5.1\'s words', () {
    final release = _read('docs/RELEASE.md');
    final en = RegExp(
      r'^- en: "(.*?)"$',
      multiLine: true,
      dotAll: true,
    ).firstMatch(release)?[1];
    final zh = RegExp(
      r'^- zh: "(.*)"$',
      multiLine: true,
    ).firstMatch(release)?[1];
    expect(en, isNotNull);
    expect(zh, isNotNull);
    expect(_fold(_guide('en', 'android')), contains(_fold(en!)));
    expect(_guide('zh', 'android'), contains(zh!));
  });

  test('no guide names a debug or development build', () {
    final build = RegExp(
      r'debug|develop(?:ment|er)\s+build|\bdev\s+build|调试|开发版|开发者版|开发构建',
      caseSensitive: false,
    );
    for (final language in _languages) {
      for (final page in [..._platforms.keys, 'other']) {
        final path = _guidePath(language, page);
        expect(_read(path), isNot(contains(build)), reason: path);
      }
    }
  });
}
