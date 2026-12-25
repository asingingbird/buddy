import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/private_notes.dart';

/// Check for updates and About's Help section in the privacy texts and the
/// settings guide, English and Chinese (2026-11-26).
String _read(String path) => File(path).readAsStringSync();

/// The text of [path] from its `## <heading>` to the next `## `.
String _section(String path, String heading) {
  final text = _read(path);
  final from = text.indexOf('\n## $heading\n');
  expect(from, greaterThanOrEqualTo(0), reason: '$path: $heading');
  final to = text.indexOf('\n## ', from + 1);
  // Folded, so a phrase is found however the page wraps it.
  return text
      .substring(from, to < 0 ? text.length : to)
      .replaceAll(RegExp(r'\s+'), ' ');
}

void main() {
  // SET-51.10 (owner, 2026-11-27, A): each release's bundle carries its
  // version in its name, and the guides install it, and update, by that
  // name.
  test('the install guides name the bundle by its version, in English and '
      'Chinese', () {
    for (final (path, words) in [
      (
        'website/content/en/install/linux.md',
        [
          "Each release's bundle carries its version in its name, such as "
              '`io.github.asingingbird.buddy-1.2.0.flatpak`.',
          'with its version in place of 1.2.0:',
          'flatpak install --user io.github.asingingbird.buddy-1.2.0.flatpak',
          "To update, download the new version's `.flatpak` from the "
              'releases page and install it the same way, with the new '
              'version in its name;',
        ],
      ),
      (
        'website/content/zh/install/linux.md',
        [
          '每个版本的安装包文件名都带有版本号，例如 `io.github.asingingbird.buddy-1.2.0.flatpak`。',
          '（把 1.2.0 换成它的版本号）：',
          'flatpak install --user io.github.asingingbird.buddy-1.2.0.flatpak',
          '如需更新，请从发布页面下载新版本的 `.flatpak`，并按同样方式安装，命令中的文件名换成新的版本号；',
        ],
      ),
    ]) {
      final text = _read(path).replaceAll(RegExp(r'\s+'), ' ');
      for (final word in words) {
        expect(text, contains(word), reason: '$path: $word');
      }
      expect(
        text,
        isNot(contains('io.github.asingingbird.buddy.flatpak')),
        reason: path,
      );
    }
  });

  // SET-57.14 A (owner, 2026-11-30, note: "the update command should only
  // upgrade buddy, "sudo apt upgrade" would upgrade all packages"): the
  // guides' update step, and About's row as the settings guide gives it,
  // upgrade Buddy alone; the install step's own `sudo apt update` stays.
  test('the Linux guides update Buddy alone with apt, in English and '
      'Chinese', () {
    const command = 'sudo apt update && sudo apt install --only-upgrade buddy';
    for (final (path, lead) in [
      (
        'website/content/en/install/linux.md',
        'Buddy updates with the rest of your system. To update only Buddy:',
      ),
      ('website/content/zh/install/linux.md', 'Buddy 会随系统一起更新。如只想更新 Buddy：'),
    ]) {
      final text = _read(path);
      final update = RegExp(
        r'\n### (?:Update|更新)\n\n(.*?)\n```bash\n(.*?)\n```',
        dotAll: true,
      ).firstMatch(text);
      expect(update, isNotNull, reason: path);
      expect(update![1]!.trim(), lead, reason: path);
      expect(update[2], command, reason: path);
      expect(text, isNot(contains('apt upgrade')), reason: path);
      // Installing still refreshes the lists and installs it.
      expect(
        text,
        contains('\nsudo apt update\nsudo apt install buddy\n'),
        reason: path,
      );
    }
    for (final (path, words) in [
      (
        'website/content/en/settings/index.md',
        'with `$command`, which updates only Buddy, shown to copy with its '
            '**Copy** button.',
      ),
      ('website/content/zh/settings/index.md', '或运行只更新 Buddy 的 `$command`，'),
    ]) {
      final text = _read(path).replaceAll(RegExp(r'\s+'), ' ');
      expect(text, contains(words), reason: path);
      expect(text, isNot(contains('apt upgrade')), reason: path);
    }
  });

  test('PRIVACY.md says what the check sends, only to the source Buddy was '
      'installed from, only when tapped, and its date moved with it', () {
    final policy = _read('PRIVACY.md');
    expect(
      policy,
      contains(
        '| Check for updates in Settings → About, only when you tap it | '
        'A request for the latest version of Buddy, at an address that '
        "names the app, with neither the app's name nor the version you run "
        'in its headers (Buddy compares on your device); for Buddy from the '
        'App Store, the address also names the country of your App Store '
        "account's storefront (for example, Japan), so Apple answers for the "
        'store you got Buddy from; it discloses your '
        "device's IP address. Buddy "
        'from Google Play, the Microsoft Store or Flathub sends no request: '
        'the row '
        'opens that store instead | Only the source Buddy was installed '
        "from: Buddy's website (asingingbird.github.io, hosted by GitHub Pages) "
        'for Buddy downloaded from the website or its release page or '
        'installed from its apt repository; Apple, for Buddy from the App '
        'Store |',
      ),
    );
    expect(policy, isNot(contains('api.github.com')));
    expect(
      policy.replaceAll(RegExp(r'\s+'), ' '),
      contains(
        '- Buddy checks for a newer version only when you tap Check for '
        'updates in Settings → About, never by itself, and only with the '
        'source you installed it from.',
      ),
    );
    final updated = RegExp(
      r'^\*\*Last updated:\*\* (\d{4}-\d{2}-\d{2})$',
      multiLine: true,
    ).firstMatch(policy);
    // Moved again with the storefront's country (SET-51.14).
    expect(
      DateTime.parse(updated![1]!).isBefore(DateTime(2026, 11, 27)),
      isFalse,
    );
  });

  test('the website\'s privacy pages say it, in English and Chinese', () {
    final en = _read('website/content/en/privacy.md');
    expect(
      en,
      contains(
        '| Tap **Check for updates** in Settings → About | Only where you got '
        "Buddy: Buddy's website (asingingbird.github.io, hosted by GitHub Pages) "
        'for a download or the apt repository, or Apple for the App Store; it '
        'sees your IP address. Buddy from Google Play, the Microsoft Store or '
        'Flathub contacts nothing and opens that store instead | A request '
        'for the latest version, at an address that names the app, with '
        'neither the app\'s name nor the version you run in its headers '
        '(Buddy compares on your device); from the App Store, the address '
        "also names your App Store account's country, so Apple answers for "
        'the store you got Buddy from |',
      ),
    );
    expect(
      en.replaceAll(RegExp(r'\s+'), ' '),
      contains(
        '**No update checks by itself.** Buddy asks for a newer version only '
        'when you tap **Check for updates** in Settings → About, and only '
        'where you got Buddy.',
      ),
    );
    final zh = _read('website/content/zh/privacy.md');
    expect(
      zh,
      contains(
        '| 在“设置 → 关于”中点击**检查更新** | 只连接你获取 Buddy 的来源：下载版或通过 '
        'apt 软件源安装的 Buddy 连接 Buddy 网站（asingingbird.github.io，由 GitHub '
        'Pages 托管），从 App Store 获取的 Buddy 连接 Apple；它会看到你的 IP 地址。'
        '从 Google Play、Microsoft Store 或 Flathub 获取的 Buddy 不连接任何服务，'
        '而是打开对应的商店 | 查询最新版本的请求，其地址含有应用名称；请求头中既不含应用名称，'
        '也不含你使用的版本号（由 Buddy 在设备上比较）；从 App Store 获取的 Buddy，'
        '地址中还含有你的 App Store 账户所在的国家或地区，以便 Apple 按你获取 Buddy 的商店回答 |',
      ),
    );
    expect(zh, contains('并且只向你获取 Buddy 的来源查询。'));
    for (final page in [en, zh]) {
      expect(page, isNot(contains('api.github.com')));
    }
  });

  // SET-51.14 (owner, 2026-11-27, C, with the note "check the app store
  // that this app is downloaded. such as if the app is downloaded from jp
  // app store, check update from jp app store"): the one request that
  // carries something about the user is named where the rule is.
  test(
    'DESIGN.md names the storefront\'s country as the owner\'s exception',
    () {
      final design = _read('DESIGN.md');
      final from = design.indexOf('### What requests say about the app');
      final section = design
          .substring(from, design.indexOf('\n## ', from))
          .replaceAll(RegExp(r'\s+'), ' ');
      expect(
        section,
        contains(
          "An App Store build's lookup also names the country of the device's "
          'App Store storefront',
        ),
      );
      expect(section, contains('SET-51.14 C'));
      expect(section, contains('if the app is downloaded from jp app store'));
      expect(section, contains('it asks without a country'));
    },
  );

  // SET-51.11: Help and Privacy policy open the build's one address each in
  // either language, the website's language menu the toggle (owner,
  // 2026-11-27: "can we just use HELP_URL and PRIVACY_POLICY_URL and add a
  // zh/en language toggle?", in place of their A's Chinese addresses).
  test('the settings guides say Help and Privacy policy open the English '
      'pages in either language, the site\'s language menu the switch', () {
    expect(
      _section('website/content/en/settings/index.md', 'About'),
      contains(
        "- Whatever Buddy's language, **Help & user guide** and **Privacy "
        'policy** open the English pages; choose 简体中文 in the language '
        'menu at the top of the page for the Chinese ones.',
      ),
    );
    expect(
      _section('website/content/zh/settings/index.md', '关于'),
      contains(
        '- 无论 Buddy 使用哪种语言，**帮助与使用指南**和**隐私政策**都会打开英文页面；'
        '在页面顶部的语言菜单中选择“简体中文”即可打开中文页面。',
      ),
    );
    expect(
      _read('DESIGN.md').replaceAll(RegExp(r'\s+'), ' '),
      contains(
        'open the one address the build names, `HELP_URL` and '
        "`PRIVACY_POLICY_URL`, whatever the app's language;",
      ),
    );
    // Nothing promises the Chinese pages or names a Chinese address.
    final docs = [
      'DESIGN.md',
      if (hasPrivateNote('docs/OWNER_PRIVACY_TODO.md'))
        'docs/OWNER_PRIVACY_TODO.md',
      'docs/RELEASE.md',
      '.github/workflows/release.yml',
      'linux/packaging/package.sh',
      for (final language in ['en', 'zh'])
        for (final file in Directory(
          'website/content/$language',
        ).listSync(recursive: true).whereType<File>())
          if (file.path.endsWith('.md')) file.path,
    ];
    for (final path in docs) {
      final text = _read(path);
      for (final word in [
        'HELP_URL_ZH',
        'PRIVACY_POLICY_URL_ZH',
        "this guide's Chinese pages",
        '会打开本指南的中文页面',
      ]) {
        expect(text, isNot(contains(word)), reason: '$path: $word');
      }
    }
  });

  test('the settings guide describes About\'s sections, Check for updates '
      'and Help, in both languages, and no debug build', () {
    for (final (path, heading, words) in [
      (
        'website/content/en/settings/index.md',
        'About',
        [
          '**Application**, **Help**, **Privacy & support** and **Your data**',
          '**Check for updates** asks only the place you got Buddy from',
          'only when you tap it',
          '**Google Play, the Microsoft Store or Flathub** keep Buddy up to '
              'date themselves',
          '**Open the App Store**',
          '**The App Store**: the row asks the App Store of your account\'s '
              'country or region, the store you got Buddy from (so the '
              'request names that country)',
          '**Download version 1.2.0**',
          '**Release notes**',
          // CH-10 (owner, 2026-11-27, note).
          'On Android it first asks which APK to download: the release has '
              'one for each kind of processor, the one best for your device '
              'is marked **Best for this device**, and those it can\'t run '
              'are grayed out; tap one to download it.',
          // SET-54.14 (owner, 2026-11-28, A).
          'An APK Android won\'t install over the Buddy you have installed, '
              'such as the 32-bit one where you have the 64-bit one, is '
              'grayed out too and says **Can\'t replace this install**.',
          // REG-315.7 (owner, 2026-11-28, A), as CH-11 A recorded.
          'If the release lists none, or none your device can run, it opens '
              'the release page instead, to pick a file there.',
          '`flatpak install --user io.github.asingingbird.buddy-1.2.0.flatpak`',
          '`sudo apt update && sudo apt install --only-upgrade buddy`',
          // CH-26 (owner, 2026-11-27, note).
          'The row says **Checking…** while it asks, with a spinning '
              '**Stop** at its end: tap it to stop asking.',
          "Couldn't check for updates",
          '**Help & user guide**, under **Help**',
        ],
      ),
      (
        'website/content/zh/settings/index.md',
        '关于',
        [
          '**应用程序**、**帮助**、**隐私与支持**和**你的数据**',
          '**检查更新**只向你获取 Buddy 的来源查询',
          '只在你点击时',
          '**Google Play、Microsoft Store 或 Flathub**会自行让 Buddy 保持最新',
          '**打开 App Store**',
          '这一行向你账户所在国家或地区的 App Store（即你获取 Buddy 的商店）查询，因此请求中含有该国家或地区',
          '**下载版本 1.2.0**',
          '**更新说明**',
          '在 Android 上，它会先询问要下载哪个 APK：每种处理器各有一个 APK，最适合你设备的那个标有**最适合这台设备**，无法运行的会变灰；点击其中一个即可下载。',
          'Android 无法覆盖安装到你现有 Buddy 上的 APK（例如已安装 64 位 APK 时的 32 位 APK）也会变灰，并显示**无法替换当前安装**。',
          '发布中没有列出 APK，或列出的 APK 都无法在你的设备上运行时，则改为打开发布页面，在那里选择文件。',
          '`flatpak install --user io.github.asingingbird.buddy-1.2.0.flatpak`',
          '`sudo apt update && sudo apt install --only-upgrade buddy`',
          '查询时这一行显示**检查中…**，末尾有一个转动的**停止**按钮，点击即可停止查询。',
          '无法检查更新',
          '**帮助与使用指南**位于**帮助**下',
        ],
      ),
    ]) {
      final about = _section(path, heading);
      for (final word in words) {
        expect(about, contains(word), reason: '$path: $word');
      }
      for (final debug in ['debug', 'development build', '调试', '开发版']) {
        expect(about.toLowerCase(), isNot(contains(debug)), reason: path);
      }
    }
    expect(
      _read('website/content/en/settings/index.md'),
      contains('| **About** | Version, Check for updates, help,'),
    );
    // SET-51.10 (owner, 2026-11-27, A): the bundle is named for its version.
    for (final path in [
      'website/content/en/settings/index.md',
      'website/content/zh/settings/index.md',
    ]) {
      expect(
        _read(path),
        isNot(contains('io.github.asingingbird.buddy.flatpak')),
      );
    }
    expect(
      _read('website/content/zh/settings/index.md'),
      contains('| **关于** | 版本、检查更新、帮助、'),
    );
  });

  // DOC-AA19: Download version opens the new version's download in the
  // browser (update_check_row.dart's launchSupportUri); Buddy itself
  // downloads and installs nothing, as the same section says.
  test('the guides say Download version opens the download, not that Buddy '
      'downloads it', () {
    for (final (path, said) in [
      (
        'website/content/en/settings/index.md',
        '**Download version 1.2.0** opens its download in your browser, to '
            'install as you installed Buddy',
      ),
      (
        'website/content/zh/settings/index.md',
        '**下载版本 1.2.0** 会在浏览器中打开它的下载，按你安装 Buddy 的方式安装',
      ),
      (
        'website/content/en/install/linux.md',
        '**Check for updates** in Settings → About opens that download in '
            'your browser and shows that command.',
      ),
      (
        'website/content/zh/install/linux.md',
        '“设置 → 关于”中的**检查更新**会在浏览器中打开该下载并显示这条命令。',
      ),
    ]) {
      final text = _read(path).replaceAll(RegExp(r'\s+'), ' ');
      expect(text, contains(said), reason: path);
      for (final claim in ['downloads it', 'About downloads', '会下载它']) {
        expect(text, isNot(contains(claim)), reason: '$path: $claim');
      }
    }
  });

  // Help & user guide is About's only: the same row on Settings' main list
  // was a duplicate (owner, 2026-11-30), so the guides' table of Settings'
  // pages lists none, and nothing sends a user to the main list for it.
  test('the settings guides and DESIGN.md place Help & user guide in About '
      'only, in both languages', () {
    for (final (path, heading, row, help, gone) in [
      (
        'website/content/en/settings/index.md',
        'About',
        '| **Help & user guide** |',
        '**Help & user guide**, under **Help**, opens this guide in your '
            'browser.',
        ["Settings' main list", 'Both appear'],
      ),
      (
        'website/content/zh/settings/index.md',
        '关于',
        '| **帮助与使用指南** |',
        '**帮助与使用指南**位于**帮助**下，会在浏览器中打开本指南。',
        ['设置主列表', '两者都'],
      ),
    ]) {
      final text = _read(path);
      expect(text, isNot(contains(row)), reason: path);
      expect(_section(path, heading), contains(help), reason: path);
      for (final word in gone) {
        expect(text, isNot(contains(word)), reason: '$path: $word');
      }
    }
    final design = _read('DESIGN.md').replaceAll(RegExp(r'\s+'), ' ');
    expect(
      design,
      contains(
        "Help (Help & user guide, the guide's one row in Settings: Settings' "
        'main list has none,',
      ),
    );
    for (final word in [
      "the same row as on Settings' main list",
      "Help (here and on Settings' list)",
    ]) {
      expect(design, isNot(contains(word)), reason: word);
    }
  });
}
