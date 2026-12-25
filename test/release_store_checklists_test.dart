import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/private_notes.dart';

// The owner's answers of 2026-11-30 on the store steps the release
// checklists name (docs/OWNER_PRIVACY_TODO.md §7 and docs/RELEASE.md):
// PLAT-40 A (each store's privacy declaration), DOC-AB33 A (the steps
// that each hold a submission) and PLAT-44.5 B (two signing keys, and how
// a user switches between Google Play and the website's APK); and of
// 2026-12-01, BD-DOC-AB33 C (Play's foreground-service video and its "why
// dataSync" cover a Draw picture as well as a reply), SE3-PLAY-FIRST-ROLLOUT
// B (a first Play or App Store release reaches everyone at once, and Play
// can't halt it), WINDOWS-ARM64 A (a native ARM64 Store package,
// planned for after the move to the public repository), BD4-IOS-PAUSE B
// (§9.2 says Pause Phased Release can't stop a first App Store version)
// and BD4-RUNBOOK-WORDING B (§8 quotes Play's whole first-release
// sentence).

String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

/// [text] from [start] up to [end].
String _between(String text, String start, String end) {
  final from = text.indexOf(start);
  expect(from, isNonNegative, reason: start);
  final to = text.indexOf(end, from);
  expect(to, greaterThan(from), reason: end);
  return text.substring(from, to);
}

/// Why the tests that read only OWNER_PRIVACY_TODO.md are skipped, or null.
final _storesSkip = skipWithoutPrivateNote('docs/OWNER_PRIVACY_TODO.md');

/// OWNER_PRIVACY_TODO.md §7, read in a test (so a missing heading fails it).
String get _stores => _between(
  _prose('docs/OWNER_PRIVACY_TODO.md'),
  '## 7. Store accounts and listings',
  '## Checks',
);

void main() {
  final release = _prose('docs/RELEASE.md');

  // Google counts as collected everything an app sends off the device;
  // Apple only what the developer or code added to the app can reach.
  test(
    'PLAT-40 §7 declares per store: Apple "Data Not Collected", Google '
    'the data each feature sends',
    skip: _storesSkip,
    () {
      final stores = _stores;
      expect(stores, isNot(contains('privacy declarations of "data not')));
      expect(stores, isNot(contains('which matches the app')));
      expect(
        stores,
        contains(
          '- privacy declarations, which differ by store because the two '
          'define "collect" differently',
        ),
      );
      expect(
        stores,
        contains(
          '- Apple\'s App Privacy: "Data Not Collected". Apple counts only '
          'data asingingbird, or code added to the app (analytics, advertising, '
          'SDKs), can reach; Buddy has none, and what a feature sends goes '
          'straight to the service the user uses.',
        ),
      );
      expect(
        stores,
        contains(
          "- Google Play's Data safety: collected, as Google counts all data "
          'an app sends off the device. Declare App activity (Other '
          'user-generated content; In-app search history), Messages (Other '
          'in-app messages), Photos and videos, Audio (Voice or sound '
          'recordings) and Files and docs: each optional, for App '
          'functionality, not processed ephemerally (the recipients keep it '
          'under their own terms) and deletable on the device. In the form, '
          'explain that the only location sent is the coordinates of a city '
          "the user picks in Weather, never the device's location. Shared: "
          'no for the providers the user sets up (a user-initiated transfer); '
          'for the key-less services Buddy picks itself (Exa and Parallel as '
          'a search fallback, Youdao, Free Dictionary, Open-Meteo, Photon, '
          'Frankfurter and ExchangeRate-API), answer shared, or explain them '
          'in the form. Encrypted in transit: yes, counting plain HTTP to a '
          "key-less server on the user's own local network (LAN-HTTP C) as "
          "the user's own server.",
        ),
      );
      // Apple's and Google's answers are two items of the one bullet.
      final raw = File('docs/OWNER_PRIVACY_TODO.md').readAsStringSync();
      expect(raw, contains('\n        - Apple\'s App Privacy: "Data Not'));
      expect(raw, contains("\n        - Google Play's Data safety: collected"));
    },
  );

  test('DOC-AB33 §7 lists Play\'s foreground service, review access and '
      'Apple 1.2\'s filtering and blocking', () {
    // The checklist's steps where it is here; the files after it always.
    for (final step in [
      if (_storesSkip == null) ...[
        '- [ ] Google Play foreground service: in Play Console → App content, '
            'declare the dataSync foreground service type. Functionality: it '
            'finishes a Chat or Workshop reply, or a Draw or Translate picture, '
            'the user started when they switch away from Buddy. Impact if '
            'deferred or stopped: a reply stops part-way and is kept as '
            'incomplete, and the user taps Continue; a picture stops as Stop '
            'leaves it, and its card offers Retry. Video: send a '
            'message, switch to another app while "Buddy is still working" '
            'shows, come back to the finished reply; then start a Draw '
            'picture, switch away and come back to the finished picture. Say '
            'why dataSync and not a user-initiated data transfer job: '
            "Buddy's running app fetches and shows the reply as it streams, or "
            'the picture as it arrives.',
        "- [ ] Review access: Buddy's main features need the user's own "
            'provider key. Give Google Play (App content → App access) and App '
            'Store Connect (App Review Information) a test key for one '
            'provider, made for the review and removed after it, and say which '
            'features need no key (on-device voice and OCR).',
        '- [ ] Apple 1.2: in the review notes, also say how Buddy meets "A '
            'method for filtering objectionable material from being posted to '
            'the app" and "The ability to block abusive users from the '
            'service": the AI providers\' own moderation filters what their '
            'models write, Buddy has no other users and nowhere to post to, and '
            'Report hides content on the device.',
      ],
    ]) {
      expect(_stores, contains(step));
    }
    // What the steps describe is what Buddy declares and shows.
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    expect(manifest, contains('android:foregroundServiceType="dataSync"'));
    // The video's second scene: Draw keeps its picture running in the same
    // service (owner, 2026-12-01, BD-DOC-AB33 C).
    expect(
      File('lib/features/draw/draw_controller.dart').readAsStringSync(),
      contains('streamBackgroundCoordinatorProvider'),
    );
    expect(
      File(
        'android/app/src/main/res/values/stream_background.xml',
      ).readAsStringSync(),
      contains('>Buddy is still working<'),
    );
    expect(
      File('lib/l10n/app_en.arb').readAsStringSync(),
      contains('"chatContinueReply": "Continue"'),
    );
  });

  test('DOC-AB33 RELEASE.md §5.4 explains runFullTrust, and §6.3 names '
      'Flathub\'s Generative AI policy', () {
    final windows = _between(release, '### 5.4 Windows', '### 5.5 Linux');
    expect(
      windows,
      contains(
        'Partner Center asks why the package declares runFullTrust, a '
        "restricted capability: on the submission's Submission options page, "
        'explain that Buddy is a desktop app (Win32, built with Flutter) '
        'packaged as MSIX, and runFullTrust lets it run as a full-trust '
        'desktop app; it declares no other restricted capability.',
      ),
    );
    // The package declares runFullTrust and no other restricted capability.
    final appx = File(
      'windows/packaging/msix/AppxManifest.xml',
    ).readAsStringSync();
    expect(
      RegExp(
        r'<rescap:Capability Name="(\w+)"',
      ).allMatches(appx).map((m) => m[1]),
      ['runFullTrust'],
    );

    final flatpak = _between(release, '### 6.3 Linux Flatpak', '### 6.4 ');
    final blockers = _between(flatpak, 'Blockers before submitting:', '```');
    expect(
      blockers,
      contains(
        "- Flathub's Generative AI policy: the submission manifest must be "
        'written by hand, with no AI-generated or AI-assisted content '
        "(disclosure doesn't exempt it); the submission pull request is "
        'opened by hand, not by an AI tool or agent; and the submission '
        'discloses the AI-generated code, documentation and packaging in '
        'Buddy, which reviewers weigh at their discretion and may reject.',
      ),
    );
  });

  test('PLAT-44.5 RELEASE.md §5.1 says a Play install and a website APK '
      'can\'t replace each other, and how a user switches', () {
    final android = _between(release, '### 5.1 Android', '### 5.2 iOS');
    expect(
      android,
      contains(
        'Play App Signing re-signs the bundle with the app signing key; your '
        'upload key only authenticates the upload. So a Play install and a '
        "website APK carry different signatures, and Android won't install "
        'one over the other. A user who moves between them makes a backup in '
        'Settings → Backup & restore, uninstalls Buddy, installs it from the '
        'other source and restores the backup.',
      ),
    );
    // The install guide's words.
    expect(
      android,
      contains(
        '"Buddy from Google Play and the APK from this website are signed '
        "with different keys, so one can't be installed over the other. To "
        'switch, make a backup in Settings → Backup & restore, uninstall '
        'Buddy, install it from the other place and restore the backup."',
      ),
    );
    final zh = RegExp(
      r'^- zh: "(.*)"$',
      multiLine: true,
    ).firstMatch(File('docs/RELEASE.md').readAsStringSync())?[1];
    expect(zh, startsWith('Google Play 版 Buddy 与本网站的 APK 使用不同的签名密钥，'));
    expect(zh, endsWith('从另一处安装后再恢复备份。'));
    // The names it uses are the app's.
    final en = File('lib/l10n/app_en.arb').readAsStringSync();
    final zhArb = File('lib/l10n/app_zh.arb').readAsStringSync();
    expect(en, contains('"settingsBackup": "Backup & restore"'));
    expect(zhArb, contains('"settingsBackup": "备份与恢复"'));
    expect(zh, contains('“设置 → 备份与恢复”'));
    // The keys are as §5.1 says: one upload key signs the AAB and the APKs.
    final workflow = File('.github/workflows/release.yml').readAsStringSync();
    expect(
      workflow,
      contains('Tagged Android artifacts are upload-key signed.'),
    );
    // The Android install guide says it, in both languages (owner,
    // 2026-12-01: "write the four guides now").
    expect(
      _prose('website/content/en/install/android.md'),
      contains(
        'Buddy from Google Play and the APK from this website are signed '
        "with different keys, so one can't be installed over the other. To "
        'switch, make a backup in Settings → Backup & restore, uninstall '
        'Buddy, install it from the other place and restore the backup.',
      ),
    );
    expect(
      File('website/content/zh/install/android.md').readAsStringSync(),
      contains(zh!),
    );
  });

  // Play and the App Store stage only updates, so Buddy's first release on
  // each reaches everyone at once, and Play can't halt it: the runbook
  // promises only what the stores do, as the Windows row already did. §8
  // quotes Play's whole first-release sentence (BD4-RUNBOOK-WORDING B), and
  // §9.2's iOS bullet says Pause Phased Release can't stop a first version,
  // as the Android bullet says of Halt rollout (BD4-IOS-PAUSE B), and, in
  // Apple's words, that a pause holds back only automatic updates.
  test('SE3-PLAY-FIRST-ROLLOUT RELEASE.md §8 says a first Play or App Store '
      'release reaches everyone, and §9.2 that neither Halt rollout nor Pause '
      'phased release can stop it', () {
    final raw = File('docs/RELEASE.md').readAsStringSync();
    final from = raw.indexOf('\n## 8. Publishing\n');
    expect(from, isNonNegative);
    final table = raw.substring(from, raw.indexOf('\n## 9. ', from));

    /// The Staged? cell of [platform]'s row in §8's table.
    String staged(String platform) {
      final row = table
          .split('\n')
          .singleWhere((line) => line.startsWith('| $platform | '));
      expect(row, endsWith(' |'), reason: platform);
      return row.substring(0, row.length - 2).split(' | ').last;
    }

    expect(
      staged('Android'),
      'Yes, for updates — start at 10%, then 25/50/100; the first release '
      "reaches everyone and can't be halted",
    );
    expect(
      staged('iOS'),
      'Yes, for updates — phased release over 7 days; the first version '
      'reaches everyone',
    );
    expect(
      staged('Windows'),
      'Yes, for updates — a gradual package rollout; the first release '
      'reaches everyone',
    );

    // The stores' own words, each page linked.
    final publishing = _between(release, '## 8. Publishing', '## 9. ');
    expect(
      publishing,
      contains(
        'Google Play and the App Store stage only updates, so Buddy\'s first '
        'release on each reaches everyone in the countries or regions it is '
        'offered in at once: Play Console Help says "Rollout percentage '
        'options are unavailable for a first release" and "If rolling out '
        'a first production release, clicking Start rollout to production '
        'publishes your app to all Google Play users in your selected '
        'countries or regions" ([Prepare and roll out a release]'
        '(https://support.google.com/googleplay/android-developer/answer/'
        '9859348)), and "Staged rollouts can only be used for app updates, '
        'not when publishing an app for the first time" ([Release app '
        'updates with staged rollouts](https://support.google.com/'
        'googleplay/android-developer/answer/6346149)); Apple offers a '
        'phased release "When you release a version update of your app" '
        '([Release a version update in '
        'phases](https://developer.apple.com/help/app-store-connect/'
        'update-your-app/release-a-version-update-in-phases/)). Play\'s '
        'first release can\'t be halted either (§9.2). Before it, §7\'s '
        'closed test is what tries the first Android build (owner, '
        '2026-12-01, SE3-PLAY-FIRST-ROLLOUT B).',
      ),
    );

    final stop = _between(release, '### 9.2 Stop the spread', '### 9.3 ');
    expect(
      stop,
      contains(
        '- **Android** — Play Console → Release → **Halt rollout**. Testers '
        'already on the bad build keep it, but no new users receive it. '
        'Halt rollout can\'t stop a first release: "You cannot halt your '
        'first release on a track", as there is no earlier release to go '
        'back to ([Halting a fully rolled-out release]'
        '(https://support.google.com/googleplay/android-developer/answer/'
        '16285429)), so a bad first release is fixed by a new version '
        '(§9.3).',
      ),
    );
    expect(
      stop,
      contains(
        '- **iOS** — App Store Connect → **Pause Phased Release**, for up to '
        '30 days in all. A pause holds back only automatic updates, as "apps '
        'and app updates in phased release can be manually downloaded from '
        'the App Store by anyone at any time". Pause Phased Release can\'t '
        'stop a first version: Apple offers a phased '
        'release "When you release a version update of your app" ([Release '
        'a version update in phases](https://developer.apple.com/help/'
        'app-store-connect/update-your-app/release-a-version-update-in-'
        'phases/)), so the first version reaches everyone at once (§8), and '
        'a bad one is fixed by a new version (§9.3). If the build is not yet '
        'live, **Remove from review** or **Reject this build**.',
      ),
    );
  });

  // Flutter builds Windows only for the PC it runs on, and GitHub's ARM64
  // Windows runner is free only on a public repository, so the native ARM64
  // package waits for the move there: §5.4 holds the plan, and nothing of
  // it is built yet.
  test('WINDOWS-ARM64 RELEASE.md §5.4 plans a native ARM64 package for '
      'after the move, and nothing builds one yet', () {
    final windows = _between(release, '### 5.4 Windows', '### 5.5 Linux');
    for (final words in [
      '**Planned: a native ARM64 Windows package (owner, 2026-12-01, '
          'WINDOWS-ARM64 A).** The package is x64 only, and `flutter build '
          'windows` builds only for the PC it runs on. After the move to '
          'the public repository, and not before, as GitHub\'s '
          '`windows-11-arm` runner is free only on public repositories '
          '("Use of the standard GitHub-hosted runners is free and '
          'unlimited on public repositories", [GitHub-hosted runners '
          'reference](https://docs.github.com/en/actions/reference/runners/'
          'github-hosted-runners); a private repository pays for it by the '
          'minute):',
      '1. `release.yml` gains a `windows-11-arm` job (4 CPUs, 16 GB there) '
          'that builds the Store channel for ARM64 and packs it.',
      '2. `pack_msix.dart` takes the architecture: for ARM64 it packs '
          '`build/windows/arm64/runner/Release` with '
          '`ProcessorArchitecture="arm64"` and the ARM64 Visual C++ runtime '
          'beside `buddy.exe`; its test (`test/tool/msix_package_test.dart`, '
          'which pins x64) and this section, §7 and §8 follow.',
      '3. Each release uploads the ARM64 `.msix` beside the x64 one, and '
          'the Store "will automatically provide each customer with the '
          'package that works best for their device" ([Upload MSIX app '
          'packages](https://learn.microsoft.com/en-us/windows/apps/publish/'
          'publish-your-app/msix/upload-app-packages)), or one '
          '`.msixbundle` with both (one more `makeappx` step).',
      '4. The Windows guide\'s Requirements name ARM PCs, in English and '
          'Chinese.',
      '5. A check of the ARM64 package on a Windows 11 ARM PC: dictation, '
          'voices, OCR, the database, file types, paste and drop.',
      'Windows 10 ARM PCs, which can\'t run the x64 package, could install '
          'it too. Until then nothing of it is built: `release.yml`, '
          '`pack_msix.dart` and the manifest stay x64, and the Windows '
          'guide keeps "x64" while the check of the x64 package on a '
          'Windows 11 ARM PC (INSTALL-GAPS.4 C, a device check), which still '
          'comes first, decides what it says about ARM PCs. Not verified '
          'yet: CI\'s '
          'Flutter setup step (`subosito/flutter-action`) on the '
          '`windows-11-arm` runner, and Flutter 3.50.1\'s Windows ARM64 '
          'engine (no download tried).',
    ]) {
      expect(windows, contains(words));
    }

    // Nothing builds or packs one yet: when something does, this plan
    // becomes §5.4's steps.
    expect(
      File('.github/workflows/release.yml').readAsStringSync(),
      isNot(contains('windows-11-arm')),
    );
    final manifest = File(
      'windows/packaging/msix/AppxManifest.xml',
    ).readAsStringSync();
    expect(
      RegExp(
        r'ProcessorArchitecture="(\w+)"',
      ).allMatches(manifest).map((m) => m[1]),
      ['x64'],
    );
    final pack = File('tool/release/pack_msix.dart').readAsStringSync();
    expect(pack, contains('build/windows/x64/runner/Release'));
    expect(pack, isNot(contains(RegExp('arm64', caseSensitive: false))));
    // The Windows guide keeps "x64" until then.
    expect(
      _prose('website/content/en/install/windows.md'),
      contains('A 64-bit Intel or AMD PC (x64).'),
    );
    expect(
      File('website/content/zh/install/windows.md').readAsStringSync(),
      contains('64 位 Intel 或 AMD 电脑（x64）。'),
    );
  });
}
