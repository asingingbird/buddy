import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The owner's answers of 2026-11-30 on the twenty-fourth review's privacy
// cards: the policy (PRIVACY.md, which the legal pages include) and the
// website's privacy pages say what Buddy asks for and sends.

const _policy = 'PRIVACY.md';
const _en = 'website/content/en/privacy.md';
const _zh = 'website/content/zh/privacy.md';

/// [path]'s text with every run of white space made one space, so a
/// sentence reads the same however its lines wrap.
String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

/// The part of [text] from [from] up to [to].
String _between(String text, String from, String to) {
  final start = text.indexOf(from);
  expect(start, isNot(-1), reason: from);
  final end = text.indexOf(to, start);
  expect(end, isNot(-1), reason: to);
  return text.substring(start, end);
}

void main() {
  test('the policy\'s Last updated is the day these answers were built, '
      'or later', () {
    final updated = RegExp(
      r'^\*\*Last updated:\*\* (\d{4}-\d{2}-\d{2})$',
      multiLine: true,
    ).firstMatch(File(_policy).readAsStringSync());
    expect(
      DateTime.parse(updated![1]!).isBefore(DateTime(2026, 11, 30)),
      isFalse,
    );
  });

  group('DOC-AB19 A: the policy and the privacy pages name every prompt', () {
    // Each permission the apps declare that the system asks the user for,
    // by the name §5 lists it under. Android's INTERNET, FOREGROUND_SERVICE,
    // FOREGROUND_SERVICE_DATA_SYNC and WAKE_LOCK are granted at install,
    // with no prompt.
    const asked = {
      'android.permission.RECORD_AUDIO': '**Microphone**',
      'android.permission.POST_NOTIFICATIONS':
          '**Notifications** (Android 13 and later)',
      // gal saves pictures with it on Android 10 and earlier.
      'android.permission.WRITE_EXTERNAL_STORAGE': '**Camera and photos**',
      'NSMicrophoneUsageDescription': '**Microphone**',
      'NSCameraUsageDescription': '**Camera and photos**',
      'NSPhotoLibraryUsageDescription': '**Camera and photos**',
      'NSPhotoLibraryAddUsageDescription': '**Camera and photos**',
      'NSLocalNetworkUsageDescription':
          '**Local network** (iPhone, iPad and Mac)',
    };
    const noPrompt = {
      'android.permission.INTERNET',
      'android.permission.FOREGROUND_SERVICE',
      'android.permission.FOREGROUND_SERVICE_DATA_SYNC',
      'android.permission.WAKE_LOCK',
    };

    String section5() => _between(
      _prose(_policy),
      '## 5. Device permissions',
      '## 6. Backups and exports',
    );

    test('§5 lists every permission the apps ask for', () {
      final declared = <String>{
        for (final m
            in RegExp(r'<uses-permission\s+android:name="([^"]+)"').allMatches(
              File(
                'android/app/src/main/AndroidManifest.xml',
              ).readAsStringSync(),
            ))
          m[1]!,
        for (final plist in ['ios', 'macos'])
          for (final m in RegExp(
            r'<key>(NS\w+UsageDescription)</key>',
          ).allMatches(File('$plist/Runner/Info.plist').readAsStringSync()))
            m[1]!,
      };
      expect(declared, contains('android.permission.POST_NOTIFICATIONS'));
      expect(declared, contains('NSLocalNetworkUsageDescription'));
      final section = section5();
      for (final permission in declared.difference(noPrompt)) {
        expect(asked, contains(permission), reason: 'new prompt: $permission');
        expect(section, contains('- ${asked[permission]}'), reason: permission);
      }
    });

    test('§5 says when each new prompt comes, after Camera and photos', () {
      const notifications =
          '- **Notifications** (Android 13 and later): asked the first time '
          'Buddy works on a reply in Chat or the Workshop, or a picture in '
          'Draw or Translate, for the notification that keeps that work going '
          'while Buddy is in the background. Refusing it doesn\'t stop the '
          'work.';
      const network =
          '- **Local network** (iPhone, iPad and Mac): asked by the system the '
          'first time Buddy reaches a server or proxy you set up on your '
          'local network, such as Ollama or LM Studio on another computer.';
      final section = section5();
      expect(section, contains('$notifications $network'));
      expect(
        section.indexOf(notifications),
        greaterThan(section.indexOf('- **Camera and photos**')),
      );
      expect(
        section.indexOf(
          'Buddy does not request access to your device\'s '
          'location.',
        ),
        greaterThan(section.indexOf(network)),
      );
    });

    test('the privacy pages add both after Microphone and camera', () {
      const en =
          '### Notifications On Android 13 and later, Buddy asks to show '
          'notifications the first time it works on a reply in Chat or the '
          'Workshop, or a picture in Draw or Translate, for the notification '
          'that keeps that work going while Buddy is in the background. You '
          'can refuse; the work still goes on. ### Local network On an '
          'iPhone, iPad or Mac, the system asks '
          'for Local Network access the first time Buddy reaches a server or '
          'proxy you set up on your local network, such as Ollama or LM '
          'Studio on another computer. Without it, Buddy can\'t reach that '
          'server. ## Diagnostics';
      const zh =
          '### 通知 在 Android 13 及以上版本，Buddy 第一次在聊天或工坊中生成回复，'
          '或在画图、翻译中处理图片时，会请求显示通知，用于在 Buddy 处于后台时让这些工作'
          '继续进行的那条通知。你可以拒绝，工作仍会继续。 ### 本地网络 在 iPhone、iPad 或 '
          'Mac 上，Buddy 第一次连接你在'
          '本地网络中设置的服务器或代理（例如另一台电脑上的 Ollama 或 LM Studio）时，'
          '系统会请求“本地网络”权限。不允许时，Buddy 无法连接该服务器。 ## 诊断信息';
      // Android asks when the first background work starts
      // (StreamBackgroundService.kt), and these are all the work that
      // starts it, each named above: a reply in Chat or the Workshop, a
      // picture in Draw or Translate.
      expect(
        File('lib/services/llm/stream_background.dart').readAsStringSync(),
        contains('enum StreamSource { chat, workshop, draw, translate }'),
      );
      expect(
        _between(_prose(_en), '### Microphone and camera', '## Backups'),
        contains(en),
      );
      expect(_between(_prose(_zh), '### 麦克风与摄像头', '## 备份'), contains(zh));
    });
  });

  // TR-49.3 A (2026-11-28): OCR sends every GIF as a PNG of its first
  // frame (fitVisionImage returns the bytes as they are only for a picture
  // within the limits that is no GIF).
  test('DOC-AB21 A: the policy and the privacy pages say OCR sends a GIF '
      'as a PNG of its first frame', () {
    final fit = File(
      'lib/features/chat/chat_attachment_policy.dart',
    ).readAsStringSync();
    expect(fit, contains('if (within && !gif) return bytes;'));
    const said = {
      _policy:
          'In OCR, Buddy fits only pictures over the documented vision size '
          'limits, and sends a GIF as a PNG of its first frame; a fitted or '
          'converted picture carries none of these details; on a phone, OCR '
          'sends the copy',
      _en:
          'In OCR, Buddy fits only images over the vision limits and sends a '
          'GIF as a PNG of its first frame; a fitted or converted image goes '
          'without these details; on a phone, OCR sends the copy',
      _zh:
          'OCR 中 Buddy 只会缩放超过视觉输入限制的图片，并把 GIF 以其第一帧的 PNG 发送；'
          '缩放或转换后的图片不带这些信息；在手机上，OCR 发送的是',
    };
    const before = {
      _policy: 'and a fitted picture carries none of these details',
      _en: 'and a fitted image goes without these details',
      _zh: '缩放后的图片不带这些信息',
    };
    for (final path in said.keys) {
      final prose = _prose(path);
      expect(prose, contains(said[path]), reason: path);
      expect(prose, isNot(contains(before[path])), reason: path);
    }
  });

  // DATA-50 A (2026-11-16): Share asks whether to include an MCP server's
  // key; Include key puts it in the file.
  group('DOC-AB22 A: the privacy texts say a shared MCP server file can '
      'carry its key', () {
    test('the Share dialog still offers Include key with its warning', () {
      final arb = File('lib/l10n/app_en.arb').readAsStringSync();
      expect(arb, contains('"mcpShareWithKey": "Include key"'));
      expect(
        arb,
        contains('Anyone who gets the file can then use the server as you.'),
      );
      expect(
        File('lib/l10n/app_zh.arb').readAsStringSync(),
        contains('"mcpShareWithKey": "包含密钥"'),
      );
    });

    test('the policy says so after the backup\'s credentials', () {
      expect(
        _prose(_policy),
        contains(
          'Credentials are excluded unless you explicitly include them. '
          'Sharing an MCP server as a Buddy share file (`.bs`) leaves its key '
          'or token out unless you choose Include key; with it, anyone who '
          'gets the file can use the server as you.',
        ),
      );
    });

    test('the privacy pages say so in Backups', () {
      expect(
        _between(_prose(_en), '## Backups', '## The services you connect'),
        contains(
          'MCP server tokens travel only with the keys. A shared MCP server '
          'file (**Share** in Settings → MCP servers) carries the server\'s '
          'key or token only if you choose **Include key**; anyone who gets '
          'that file can use the server as you.',
        ),
      );
      expect(
        _between(_prose(_zh), '## 备份', '## 你接入的服务'),
        contains(
          'MCP 服务器令牌只随密钥一起备份。分享的 MCP 服务器文件（“设置 → MCP 服务器”中的'
          '**分享**）只有在你选择**包含密钥**时才带有该服务器的密钥或令牌；'
          '拿到文件的人就能以你的身份使用该服务器。',
        ),
      );
    });

    test('the four summaries name the backup and the shared file', () {
      const said = {
        _en:
            '- **Your API keys stay on your device** and are sent only to the '
            'provider they belong to, unless you include them in a backup or '
            'a shared MCP server file.',
        _zh:
            '- **你的 API 密钥保存在你的设备上**，并且只会发送给对应的服务商，'
            '除非你把它们放进备份或分享的 MCP 服务器文件。',
        'website/content/en/index.md':
            'Your API keys are stored encrypted on your device and are sent '
            'only to the provider they belong to, unless you include them in '
            'a backup or a shared MCP server file.',
        'website/content/zh/index.md':
            'API 密钥加密保存在你的设备上，并且只会发送给对应的服务商，'
            '除非你把它们放进备份或分享的 MCP 服务器文件。',
        // A provider's key can't go in a share file: only MCP servers have
        // Include key.
        'website/content/en/providers.md':
            'Your API key is stored encrypted on your device and is sent only '
            'to that provider, unless you include it in a backup.',
        'website/content/zh/providers.md':
            '你的 API 密钥加密保存在你的设备上，并且只会发送给对应的服务商，除非你把它放进备份。',
        'website/content/en/settings/mcp-servers.md':
            'API keys and tokens stay in your device\'s key store and go only '
            'to their own server, unless you include them in a backup or, '
            'with **Include key**, in a shared server file.',
        'website/content/zh/settings/mcp-servers.md':
            'API 密钥和令牌保存在设备的密钥库中，只发送给各自的服务器，'
            '除非你把它们放进备份，或分享时选择**包含密钥**放进分享文件。',
      };
      for (final MapEntry(key: path, value: text) in said.entries) {
        expect(_prose(path), contains(text), reason: path);
      }
      // No summary still ends where the key stays.
      for (final (path, stale) in [
        (_en, 'are sent only to the provider they belong to.'),
        (_zh, '并且只会发送给对应的服务商。'),
        ('website/content/en/index.md', 'the provider they belong to. See'),
        ('website/content/zh/index.md', '并且只会发送给对应的服务商。'),
        ('website/content/en/providers.md', 'is sent only to that provider.'),
        ('website/content/zh/providers.md', '并且只会发送给对应的服务商。'),
        (
          'website/content/en/settings/mcp-servers.md',
          'go only to their own server.',
        ),
        ('website/content/zh/settings/mcp-servers.md', '只发送给各自的服务器。'),
      ]) {
        expect(_prose(path), isNot(contains(stale)), reason: path);
      }
    });
  });
}
