// The owner's answers of 2026-11-27 (twenty-second-review page) on the
// legal texts, the release runbook, the guides and the privacy checklist.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

/// [path]'s text with line breaks folded, so a sentence is found however the
/// file wraps it.
String _prose(String path) => _read(path).replaceAll(RegExp(r'\s+'), ' ');

void main() {
  group('the policy, as updated for the public repo', () {
    test('DOC-Z06 A: §4 names a proxy you configure, not asingingbird', () {
      final policy = _prose('PRIVACY.md');
      expect(
        policy,
        contains(
          'Buddy transmits the information required for that feature from '
          'your device to that provider, directly or through a proxy you '
          'configure (see Proxy below), and not through asingingbird. '
          'asingingbird does not receive',
        ),
      );
      expect(policy, isNot(contains('that feature directly from your device')));
    });

    test('DOC-Z07 A: the encrypted format is the same either way', () {
      for (final path in ['PRIVACY.md', 'website/content/en/privacy.md']) {
        expect(
          _prose(path),
          contains(
            'Native AES-GCM is used where supported, with a compatible Dart '
            'fallback; the encrypted format is the same either way.',
          ),
          reason: path,
        );
      }
      expect(
        _read('website/content/zh/privacy.md'),
        contains('在支持的平台使用原生 AES-GCM，其他平台使用兼容的 Dart 实现，两者的加密格式相同。'),
      );
    });

    test('DOC-Z16-POLICY A: the Dictionary row names Sentence of the day', () {
      final row = _read(
        'PRIVACY.md',
      ).split('\n').singleWhere((l) => l.startsWith('| Dictionary |'));
      expect(
        row,
        contains(
          '| The words you look up; when a Lookup model is set, each new word '
          'also goes to it for Forms & synonyms, and missing meanings use AI '
          'fallback; with Sentence of the day on, the first time you open '
          'Lookup each day, a request to that model for a quotation, with no '
          'word of yours in it |',
        ),
      );
    });

    test('the policy\'s Last updated moved with them', () {
      final updated = RegExp(
        r'^\*\*Last updated:\*\* (\d{4}-\d{2}-\d{2})$',
        multiLine: true,
      ).firstMatch(_read('PRIVACY.md'));
      expect(
        DateTime.parse(updated![1]!).isBefore(DateTime(2026, 11, 27)),
        isFalse,
      );
    });
  });

  group('DOC-Z05 A: a proxy on another device and Local Network access', () {
    const en =
        'Buddy connects to local AI servers and proxies you configure, such '
        'as Ollama, LM Studio or a proxy on another device.';
    const zh = 'Buddy 会连接你配置的本地 AI 服务器和代理，例如 Ollama、LM Studio 或其他设备上的代理。';

    String? usage(String path) => RegExp(
      r'"?NSLocalNetworkUsageDescription"?\s*(?:</key>\s*<string>|=\s*")'
      r'([^<"]+)',
    ).firstMatch(_read(path))?[1];

    for (final platform in ['ios', 'macos']) {
      test('$platform\'s prompt names the proxy, en and zh', () {
        expect(usage('$platform/Runner/Info.plist'), en);
        expect(usage('$platform/Runner/en.lproj/InfoPlist.strings'), en);
        expect(usage('$platform/Runner/zh-Hans.lproj/InfoPlist.strings'), zh);
      });
    }

    test('the Network guides say how to allow it, after the unreachable '
        'proxy', () {
      final enGuide = _prose('website/content/en/settings/index.md');
      const enText =
          'On an iPhone, iPad or Mac, a proxy on another device of your '
          'network needs Local Network access: allow it when Buddy asks, or '
          'later in the iPhone\'s Settings → Privacy & Security → Local '
          'Network (on a Mac, System Settings → Privacy & Security → Local '
          'Network). Without it, every request fails with *"Can\'t reach the '
          // The stand-in unspaced, as the guides write every one (owner,
          // 2026-11-06; the option wrote "at …").
          'proxy at…"*.';
      expect(enGuide, contains(enText));
      expect(
        enGuide.indexOf(enText),
        greaterThan(enGuide.indexOf('If Buddy can\'t reach the proxy')),
      );
      expect(
        enGuide.indexOf(enText),
        lessThan(enGuide.indexOf('Backups include the proxy')),
      );
      final zhGuide = _read('website/content/zh/settings/index.md');
      const zhText =
          '在 iPhone、iPad 或 Mac 上，使用网络中其他设备上的代理需要“本地网络”权限：'
          'Buddy 询问时选择允许，或之后在 iPhone 的“设置 → 隐私与安全性 → 本地网络”中开启'
          '（Mac 上为“系统设置 → 隐私与安全性 → 本地网络”）。否则每个请求都会失败，'
          '并显示“无法连接代理…”。';
      expect(zhGuide, contains(zhText));
      expect(
        zhGuide.indexOf(zhText),
        greaterThan(zhGuide.indexOf('如果 Buddy 无法连接代理')),
      );
      expect(zhGuide.indexOf(zhText), lessThan(zhGuide.indexOf('备份会与其他设置')));
    });
  });

  test('PLAT-33.2 A: §5.2 records export compliance before the upload', () {
    final runbook = _read('docs/RELEASE.md');
    final from = runbook.indexOf('### 5.2 iOS');
    final upload = runbook.indexOf('\nUpload:\n', from);
    final to = runbook.indexOf('### 5.3 macOS', from);
    expect(upload, greaterThan(from));
    final before = runbook
        .substring(from, upload)
        .replaceAll(RegExp(r'\s+'), ' ');
    expect(
      before,
      contains(
        '**Export compliance:** before the first upload, the owner answers '
        'App Store Connect\'s encryption questions once (Buddy encrypts '
        'backups with AES-GCM, beyond HTTPS) and '
        '`ITSAppUsesNonExemptEncryption` is set in `ios/Runner/Info.plist` '
        '(and `macos/Runner/Info.plist` for a Mac App Store build) to match, '
        'so later uploads don\'t stop at Missing Compliance.',
      ),
    );
    // Whether an exemption applies is the owner's legal answer, not a
    // builder's: the step names it, and no value is written for them.
    expect(before, contains('`false` only if the owner confirms'));
    expect(runbook.substring(upload, to), isNot(contains('Export compliance')));
  });

  group('DOC-Z34 A: the guides say what a user does and sees', () {
    /// The guides, en and zh, each by its path under its language's folder.
    Map<String, String> guides(String language) {
      final root = Directory('website/content/$language');
      return {
        for (final file in root.listSync(recursive: true).whereType<File>())
          if (file.path.endsWith('.md'))
            file.path.substring(root.path.length + 1): file.readAsStringSync(),
      };
    }

    // The sizes in pixels a user meets, which stay in the guides: the
    // smallest window Buddy needs, the picture caps, and Text size's value.
    // Every other size is layout, DESIGN.md's (owner, 2026-11-27).
    const limits = {
      'getting-started.md': {320, 400, 296},
      'privacy.md': {2048, 4096},
      'tools/chat.md': {2048},
      'tools/agents.md': {2048},
      'tools/draw.md': {4096, 2048},
      'tools/ocr.md': {8000, 4096},
      'settings/index.md': {14},
    };
    final size = RegExp(
      r'(\d[\d,]*)[\s-]*(?:logical\s+)?(?:px\b|pixels?\b|像素(?!尺寸))',
    );

    for (final language in ['en', 'zh']) {
      test('$language: no pixel size but the limits a user meets', () {
        final pages = guides(language);
        expect(pages, contains('getting-started.md'));
        for (final MapEntry(key: name, value: text) in pages.entries) {
          final sizes = {
            for (final m in size.allMatches(text))
              int.parse(m[1]!.replaceAll(',', '')),
          };
          expect(
            sizes.difference(limits[name] ?? const <int>{}),
            isEmpty,
            reason: '$language/$name',
          );
          // Nor a bare px.
          expect(
            RegExp(r'\bpx\b').allMatches(text).length,
            RegExp(r'\d[\s-]*px\b').allMatches(text).length,
            reason: '$language/$name',
          );
        }
        // The window limit stays; the Chinese writes 像素 (DOC-AB28).
        expect(
          pages['getting-started.md'],
          contains(language == 'en' ? '320 px' : '320 像素'),
        );
      });
    }

    test('en: no gaps, insets, centring or colour rules', () {
      final layout = RegExp(
        r'\b(?:gaps?|insets?|padding|margins?|spacing|centered|centred|'
        r'aligns?|aligned|line height|tap target|contrasting)\b',
        caseSensitive: false,
      );
      for (final MapEntry(key: name, value: text) in guides('en').entries) {
        final prose = text.replaceAll(RegExp(r'\s+'), ' ');
        expect(
          layout.allMatches(prose).map((m) => m[0]),
          isEmpty,
          reason: 'en/$name',
        );
      }
      final prose = {
        for (final e in guides('en').entries)
          e.key: e.value.replaceAll(RegExp(r'\s+'), ' '),
      };
      // The owner's four examples.
      expect(prose['on-device.md'], isNot(contains('section gaps')));
      expect(
        prose['getting-started.md'],
        isNot(contains('Status labels stay readable')),
      );
      expect(prose['settings/index.md'], isNot(contains('16 px inset')));
      expect(prose['tools/weather.md'], isNot(contains('600 px column')));
    });

    test('zh: no gaps, insets, centring or colour rules', () {
      final layout = RegExp('间距|边距|留白|居中|中央|对齐|齐平|对比色|清晰对比|行高|点击区域');
      for (final MapEntry(key: name, value: text) in guides('zh').entries) {
        expect(
          layout.allMatches(text).map((m) => m[0]),
          isEmpty,
          reason: 'zh/$name',
        );
      }
      final pages = guides('zh');
      expect(pages['on-device.md'], isNot(contains('较大分区间距')));
      expect(pages['getting-started.md'], isNot(contains('状态标签在浅色和深色外观下')));
      expect(pages['settings/index.md'], isNot(contains('16 像素边距')));
      expect(pages['tools/weather.md'], isNot(contains('600 px 栏')));
    });

    // DOC-AA28: where a badge or a separator sits, where a line ends and
    // which cards share a height are layout too, DESIGN.md's.
    test('no placement notes', () {
      for (final (language, notes) in [
        (
          'en',
          [
            'same height',
            'badge sits',
            'ends before the Copy button',
            'separator dot',
          ],
        ),
        ('zh', ['高度相同', '标签位于', '按钮之前结束', '分隔点']),
      ]) {
        for (final MapEntry(key: name, value: text) in guides(
          language,
        ).entries) {
          final prose = text.replaceAll(RegExp(r'\s+'), ' ');
          for (final note in notes) {
            expect(prose, isNot(contains(note)), reason: '$language/$name');
          }
        }
      }
    });

    test('the runbook\'s user-guide step says where layout goes', () {
      expect(
        _prose('docs/RELEASE.md'),
        contains(
          'Layout details (pixel sizes, gaps, insets, centring, colour rules) '
          'belong in `DESIGN.md`, not the guides; limits a user meets '
          '(window, file and picture sizes) stay in the guides (owner, '
          '2026-11-27, DOC-Z34 A;',
        ),
      );
    });
  });
}
