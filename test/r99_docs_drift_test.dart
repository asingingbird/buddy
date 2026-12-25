import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'support/private_notes.dart';

// The twenty-fourth review's lines on the design notes, the developer docs,
// the runbook and the guides (2026-11-30): they say what the app does now.

String _read(String path) => File(path).readAsStringSync();

String _fold(String text) => text.replaceAll(RegExp(r'\s+'), ' ');

/// [path]'s text with line breaks folded, so a sentence is found however the
/// file wraps it.
String _prose(String path) => _read(path).replaceAll(RegExp(r'\s+'), ' ');

void main() {
  // af1cd71c (owner, 2026-11-28) gave Settings › MCP servers the built-in
  // servers' logos and left the glyphs elsewhere.
  test('DOC-AB01 DESIGN.md says only Settings draws the MCP logos', () {
    expect(
      _read('lib/features/settings/mcp/mcp_widgets.dart'),
      contains('class McpServerLeading'),
    );
    final design = _prose('DESIGN.md');
    expect(design, isNot(contains("server's own icon, as Settings does")));
    expect(
      design,
      contains(
        "the agent pages and the Workshop's proposal card draw each gallery "
        "server's own glyph (`mcpServerIcon`, XC-61.5 A); Settings › MCP "
        "servers leads the built-in servers with their owners' logos",
      ),
    );
  });

  // A second launch hands its argument to the first Buddy
  // (windows/runner/main.cpp); Start-Process on a file starts the file's
  // default app, which for a picture is not Buddy.
  test('DOC-AB05 the DC-110 recipe launches the Debug runner with files '
      'Buddy opens', () {
    final readme = _read('tool/dev/README.md');
    final section = readme.substring(
      readme.indexOf('### Windows: BUDDY_START_DELAY_MS'),
    );
    final block = section.substring(
      section.indexOf('```'),
      section.indexOf('```', section.indexOf('```') + 3),
    );
    expect(
      block,
      contains(r'$buddy = (Resolve-Path .\build\windows\x64\runner\Debug'),
    );
    final registered = RegExp(
      r"'(\.[a-z]+)' = 'io\.github\.asingingbird\.buddy\.",
    ).allMatches(_read('windows/register_file_types.ps1')).map((m) => m[1]);
    final launches = block
        .split('\n')
        .where((l) => l.startsWith('Start-Process'))
        .toList();
    expect(launches, hasLength(4));
    for (final line in launches) {
      expect(line, startsWith(r'Start-Process $buddy'), reason: line);
      for (final file in RegExp(r'\\(\w+(\.\w+))"').allMatches(line)) {
        expect(registered, contains(file[2]), reason: line);
      }
    }
  });

  // LAN-HTTP C (owner, 2026-11-29, 115465b2): plain HTTP also reaches a
  // local network address while no key goes with the request.
  test('DOC-AB06 the design docs name the key-less LAN case beside '
      'loopback', () {
    final rule = RegExp(
      r'(?:HTTP|http://)`?\s[^.;|]{0,30}?(?:loopback|localhost)',
    );
    for (final path in [
      'docs/MCP_PLAN.md',
      'docs/AGENT_DESIGN.md',
      'docs/BACKUP_SECRETS_DESIGN.md',
    ]) {
      final text = _prose(path);
      for (final m in rule.allMatches(text)) {
        final after = text.substring(m.start, min(text.length, m.end + 160));
        expect(after, contains('local network'), reason: '$path: $after');
      }
    }
    final plan = _prose('docs/MCP_PLAN.md');
    expect(plan, contains('| 10 | LAN HTTP | Answered (owner, 2026-11-29, '));
    expect(
      plan,
      contains(
        'such as Home Assistant with its long-lived token, '
        'still needs HTTPS',
      ),
    );
  });

  test('DOC-AB07 AGENT_DESIGN.md: the proxy path, Share and the in-process '
      'server', () {
    final design = _prose('docs/AGENT_DESIGN.md');
    // web_fetch with the user's proxy on: only the name-level refusals run
    // here (web_fetcher.dart's _checkName before the proxied fetch).
    expect(
      _read('lib/services/web/web_fetcher.dart'),
      contains('if (proxy.enabled && !proxy.goesDirect(uri.host)) {'),
    );
    final rules = design.substring(
      design.indexOf('Hosts without a dot, `localhost`, and addresses'),
      design.indexOf('A host whose last label is a number'),
    );
    expect(rules, contains("with Settings › Network's proxy on"));
    expect(rules, contains('only the name-level refusals run'));
    // The agent's and the skill's menus say Share (app_en.arb actionShare).
    final en = jsonDecode(_read('lib/l10n/app_en.arb')) as Map<String, dynamic>;
    expect(en['actionShare'], 'Share');
    expect(design, isNot(contains('*Share…*')));
    expect(design, contains('agent menu → *Share* writes'));
    expect(design, contains("A skill's *Share* asks first"));
    // mcp_server.dart sends no notification (the header says so too).
    expect(
      _read('lib/services/mcp/mcp_server.dart'),
      isNot(contains('notification')),
    );
    expect(
      design,
      contains(
        'mcp_server.dart in-process MCP server interface (tools/list, '
        'tools/call) ',
      ),
    );
  });

  // b059b622 (owner, 2026-11-30, "do A"): SUPPORT_EMAIL, PRIVACY_POLICY_URL
  // and HELP_URL are compiled in, so no build passes them.
  test('DOC-AB09 RELEASE.md tells no build to pass the public values', () {
    expect(
      _read('lib/core/support_config.dart'),
      contains('const String defaultHelpUrl ='),
    );
    final release = _prose('docs/RELEASE.md');
    expect(release, isNot(contains('public defines')));
    expect(
      RegExp(
        r'\bpass(?:es)?\b[^.()|]*(?:three|other) public values',
      ).hasMatch(release),
      isFalse,
    );
    expect(
      release,
      contains(
        'must pass `--dart-define=DIST_CHANNEL=flathub` (the three public '
        'values are compiled in, §4.2)',
      ),
    );
  });

  // Google Play: a personal account created after 2023-11-13 runs a closed
  // test with at least 12 testers for 14 days, then applies for production
  // access, before its first production release (support.google.com,
  // answer 14151465; OWNER_PRIVACY_TODO.md §7).
  test('DOC-AB11 RELEASE.md names Play\'s closed test before the first '
      'Android production release', () {
    final release = _prose('docs/RELEASE.md');
    final internal = release.substring(
      release.indexOf('## 7. Internal testing'),
      release.indexOf('## 8. Publishing'),
    );
    for (final words in [
      'closed test',
      'at least 12 testers',
      'at least 14 days',
      'Apply for production',
      'answer/14151465',
    ]) {
      expect(internal, contains(words));
    }
    final publishing = release.substring(
      release.indexOf('## 8. Publishing'),
      release.indexOf('## 9. Rollback'),
    );
    final android = publishing.substring(
      publishing.indexOf('| Android | Promote internal → production'),
    );
    expect(
      android.substring(0, android.indexOf(' | Yes')),
      contains('closed test and production access are done, §7'),
    );
  });

  // The research notes are history; where their bodies speak of Buddy in
  // the present they say what Buddy is now.
  test('DOC-AB13 the speech research notes don\'t describe a gone Buddy', () {
    final catalog = _read(
      'lib/services/speech/models/speech_model_catalog.dart',
    );
    for (final gone in ['zipformer', 'whisper', 'piper', 'amy']) {
      expect(catalog.toLowerCase(), isNot(contains("'sherpa-$gone")));
    }
    final sherpa = _prose('docs/SHERPA_MODEL_CATALOG.md');
    for (final stale in [
      'Buddy currently ships',
      'Buddy ships tiny.en',
      'Buddy ships `amy-low`',
      "Gaps in Buddy's current",
      'Buddy ships `whisper-tiny.en`',
      "Buddy's streaming model is",
    ]) {
      expect(sherpa, isNot(contains(stale)));
    }
    expect(_read('lib/app/router.dart'), isNot(contains("'/voice'")));
    expect(_read('pubspec.yaml'), isNot(contains('flutter_tts')));
    final plan = _prose('docs/VOICE_CONVERSATION_PLAN.md');
    expect(plan, contains('remained then (deep-link valid)'));
    expect(plan, contains('Since removed: `/voice` and ImmersiveVoiceScreen'));
    final warning = plan.substring(
      plan.indexOf('## Known build warning: Swift Package Manager (macOS)'),
    );
    expect(warning, contains('*(Historical, July 2026: no longer seen.'));
    final tts = _prose('docs/TTS_BACKEND_RESEARCH.md');
    final status = tts.substring(0, tts.indexOf('## 1. Decision summary'));
    expect(status, contains('**Status (2026-11-30):** historical research'));
    expect(status, contains('American English only'));
    // The status is a quote: its lines' markers left out.
    expect(
      status.replaceAll(' > ', ' '),
      contains(
        '"This is the intended scope, not a gap to fill". Every other '
        'language, Chinese included, is read by a cloud read-aloud model',
      ),
    );
    expect(status, isNot(contains('docs/review')));
    expect(status, contains('**Voice & speech**'));
  });

  test(
    'DOC-AB14 MCP_PLAN.md: a call\'s details and the tool loop as built',
    () {
      final plan = _prose('docs/MCP_PLAN.md');
      // CHAT-54.3 (owner, 2026-11-25/26): no Formatted / Raw switch; Output
      // as Markdown with code blocks, Copy and Save on Input and Output.
      expect(
        _read('lib/features/chat/mcp_tool_widgets.dart'),
        contains('SaveToFileButton('),
      );
      expect(plan, isNot(contains('Formatted, with JSON laid out, or Raw')));
      expect(
        plan,
        contains('There is no Formatted / Raw switch (owner, 2026-11-25'),
      );
      expect(plan, contains('Input and Output each have Copy and Save'));
      // The request class is ChatTurnRequest; line numbers go stale, so the
      // loop is cited by name.
      final llm = _read('lib/services/llm/llm_service.dart');
      expect(llm, contains('class ChatTurnRequest {'));
      expect(llm, contains("'Unknown tool: \${call.name}'"));
      expect(RegExp(r'\bChatRequest\b').hasMatch(plan), isFalse);
      expect(RegExp(r'llm_service\.dart:\d').hasMatch(plan), isFalse);
    },
  );

  group('DOC-AB15 the image translation design up to 2026-11-30', () {
    final doc = _read('docs/IMAGE_TRANSLATION_DESIGN.md');
    String between(String start, String end) {
      final from = doc.indexOf(start);
      return _fold(doc.substring(from, doc.indexOf(end, from)));
    }

    test('§2 and §9 name the Translate and OCR answers of 2026-11-28 to '
        '2026-11-30', () {
      final inForce = between('## 2. Owner decisions in force', '## 3.');
      final status = between('## 9. Status', '## 10.');
      const records = 'docs/review/decisions';
      for (final (record, ids) in [
        (
          '$records/2026-11-28-twenty-third-review-decisions.md',
          ['TR-01', 'TR-49.3', 'TR-49.5', 'TR-49.6', 'DOC-AA15.15'],
        ),
        (
          '$records/2026-11-29-twenty-third-review-choices.md',
          [
            'TR48-READINGS',
            'REG3153-TILT',
            'TR491-LARGE',
            'GIF-UNDECODABLE',
            'TR01-READINGS',
            'TR496-WAIT',
          ],
        ),
        (
          '$records/2026-11-30-twenty-third-review-choices-2.md',
          ['TILT-ROOM', 'TR01-LANGUAGE'],
        ),
      ]) {
        final text = hasPrivateNote(record) ? _read(record) : null;
        for (final id in ids) {
          if (text != null) {
            expect(text, contains('**$id'), reason: '$record: $id');
          }
          expect(inForce, contains('$id '), reason: '§2: $id');
          expect(status, contains('$id '), reason: '§9: $id');
        }
      }
    });

    test('the readings kept on 2026-11-29 are credited to their cards', () {
      final design = _fold(doc);
      expect(
        design,
        contains(
          'never below its first source line, so a paragraph drawn larger '
          'than its boxes still has its plate behind its first line (owner, '
          '2026-11-29, TR491-LARGE A)',
        ),
      );
      expect(
        design,
        contains(
          'an accent never changing how a label is laid out (owner, '
          '2026-11-29, REG3153-TILT A)',
        ),
      );
      expect(
        design,
        contains('over their padding (owner, 2026-11-29, TR48-READINGS A'),
      );
    });

    // translate_overlay.dart hands a tilted page's units the grown columns'
    // bounds turned into their frame (TR-50, kept as built: TILT-ROOM A).
    test('§5.8 says a tilted page keeps clear of the turned bounds', () {
      expect(
        _read('lib/features/translate/translate_overlay.dart'),
        contains('-tilt,'),
      );
      final vertical = between('### 5.8 Vertical text', '### 5.9');
      expect(vertical, isNot(contains("a tilted page's units at its tilt")));
      expect(
        vertical,
        contains(
          "A tilted page's units keep clear of the grown column's bounds "
          'turned into their frame',
        ),
      );
      expect(vertical, contains('(owner, 2026-11-30, TILT-ROOM A; TR-50)'));
    });
  });

  // ARCHITECTURE.md is a June draft; its header flags each claim the code
  // contradicts.
  test('DOC-AB16 ARCHITECTURE.md\'s header flags Incognito\'s attachments, '
      'the logger and the WAQI token', () {
    final arch = _prose('docs/ARCHITECTURE.md');
    final header = arch.substring(0, arch.indexOf('## 1. Product Definition'));
    // An Incognito chat's attachments are rows and noted in app_meta.
    expect(
      _read('lib/data/attachments/attachment_store.dart'),
      contains("'attachments.incognito'"),
    );
    expect(header, contains('An Incognito chat writes no session or message'));
    expect(header, contains('`attachments.incognito`'));
    // No redaction and no diagnostics export.
    final log = _read('lib/core/log.dart');
    expect(log.toLowerCase(), isNot(contains('redact')));
    expect(header, contains('There is no redacting logger'));
    expect(header, contains('"export diagnostics"'));
    // The WAQI token lives in the key store since a launch moved it there
    // (owner, 2026-11-30, DOC-AB17 B), so §6.1 holds.
    expect(
      _read('lib/services/weather/waqi_token_store.dart'),
      contains("static const keyRef = 'weather.waqiToken';"),
    );
    expect(header, isNot(contains('is a settings value in the database')));
    expect(header, contains('API keys and the WAQI weather token'));
    expect(header, contains('live in the secure key store'));
  });

  // Since 5d64cb99 the Workshop helper's agents_list and agent_get read
  // Draw agents too (test/workshop_test.dart reads Draw agent d1).
  test('DOC-AB18 the privacy pages say the Workshop helper reads Draw '
      'agents too', () {
    expect(
      _read('lib/services/mcp/buddy_agents_server.dart'),
      contains("List the user's Chat and Draw agents"),
    );
    final en = _prose('website/content/en/privacy.md');
    expect(en, isNot(contains('full text of chat agents')));
    expect(
      en,
      contains(
        'the Workshop helper can read the full text of the Chat and Draw '
        'agents and the skills in your library',
      ),
    );
    final zh = _read('website/content/zh/privacy.md');
    expect(zh, isNot(contains('库中聊天智能体与技能')));
    expect(zh, contains('工坊助手可读取库中聊天和画图智能体以及技能的全文'));
  });

  // secure_key_store_provider.dart: Linux's own 0600 file; elsewhere
  // flutter_secure_storage (Keychain, Keystore-backed, Windows' DPAPI file),
  // as the same pages say under the table.
  test('DOC-AB23 the privacy pages\' storage table names each platform\'s '
      'key store', () {
    expect(
      _read('lib/data/secure/secure_key_store_provider.dart'),
      contains('return KeyringSecureKeyStore('),
    );
    for (final (path, row, store) in [
      (
        'website/content/en/privacy.md',
        "| API keys, MCP server tokens and a proxy's password |",
        "Your system's secure key store: the Keychain on iPhone, iPad and "
            'Mac, Keystore-backed storage on Android, and an encrypted file in '
            'your user data folder on Windows and Linux',
      ),
      (
        'website/content/zh/privacy.md',
        '| API 密钥、MCP 服务器令牌与代理密码 |',
        '系统的安全密钥存储：iPhone、iPad 和 Mac 上为钥匙串，Android 上为 '
            'Keystore 支持的存储，Windows 和 Linux 上为用户数据文件夹中的加密文件',
      ),
    ]) {
      final line = _read(
        path,
      ).split('\n').singleWhere((l) => l.startsWith(row));
      expect(line, contains(store), reason: path);
    }
  });

  // LAN-HTTP C (owner, 2026-11-29): plain HTTP to localhost and, with no
  // key, to the local network; the same guides say so under Authentication.
  test('DOC-AB24 the MCP servers guides don\'t limit servers to HTTPS', () {
    final en = _prose('website/content/en/settings/mcp-servers.md');
    expect(en, isNot(contains('web address (HTTPS) on every platform')));
    expect(en, isNot(contains('serve it over HTTPS yourself')));
    expect(
      en,
      contains(
        'HTTPS, or plain HTTP for `localhost` and, with no key, for a server '
        'on your local network',
      ),
    );
    expect(
      en,
      contains(
        'at its `http://localhost` address on the computer that runs Buddy, '
        'at a plain `http://` address on your local network with '
        '**Authentication** set to **None**, or over HTTPS',
      ),
    );
    final zh = _read('website/content/zh/settings/mcp-servers.md');
    expect(zh, isNot(contains('通过网址（HTTPS）连接服务器')));
    expect(zh, isNot(contains('通过 HTTPS 提供它，也可以')));
    expect(zh, contains('普通 HTTP 只用于 `localhost`，以及不带密钥的局域网服务器'));
    expect(zh, contains('在**身份验证**为**无**时使用局域网中的普通 `http://` 地址'));
  });

  // DOC-AA15.14 B (owner, 2026-11-28): the Workshop has a sentence of its
  // own; Free talk has one too (REG-314.5 A).
  test('DOC-AB25 the Chat guides give Chat, the Workshop and Free talk a '
      'tool-limit warning each', () {
    final arb = _read('lib/l10n/app_en.arb');
    for (final key in [
      '"mcpChatToolCap": "This chat\'s MCP servers',
      '"mcpWorkshopToolCap": "This session\'s MCP servers',
      '"mcpCallToolCap": "This call\'s MCP servers',
    ]) {
      expect(arb, contains(key));
    }
    expect(
      _read('lib/l10n/app_zh.arb'),
      contains('"mcpWorkshopToolCap": "此会话的 MCP 服务器'),
    );
    final en = _prose('website/content/en/tools/chat.md');
    expect(en, isNot(contains('share the tool-limit warning')));
    expect(
      en,
      contains(
        "Chat, the Workshop and Call's Free talk each warn in their own words "
        "(“This chat's MCP servers…”, “This session's…”, “This call's…”)",
      ),
    );
    final zh = _read('website/content/zh/tools/chat.md');
    expect(zh, isNot(contains('共用工具数量限制提示')));
    expect(zh, contains('聊天、工坊和通话的自由对话各自显示提示'));
    expect(zh, contains('“此会话的 MCP 服务器……”'));
  });

  // b059b622 (owner, 2026-11-30, "do A"): every build carries the published
  // guide, policy and support values, so no row depends on the build.
  test('DOC-AB26 the Settings guides make no About row depend on the build', () {
    // The main list's Help row, while there is one, opens this guide.
    for (final (path, row, opens) in [
      (
        'website/content/en/settings/index.md',
        '| **Help & user guide** |',
        'Opens this guide in your browser',
      ),
      ('website/content/zh/settings/index.md', '| **帮助与使用指南** |', '在浏览器中打开本指南'),
    ]) {
      for (final line in _read(path).split('\n')) {
        if (line.startsWith(row)) expect(line, contains(opens), reason: path);
      }
    }
    expect(
      _read('lib/core/support_config.dart'),
      contains("const String defaultHelpUrl = 'https://"),
    );
    final en = _prose('website/content/en/settings/index.md');
    for (final stale in [
      'configured guide URL',
      'hidden when none is configured',
      'configures a guide URL',
      'configured by the build',
      'a build is official',
    ]) {
      expect(en, isNot(contains(stale)));
    }
    expect(
      en,
      contains(
        '**Privacy policy** opens the privacy policy. For bugs or questions, '
        'use [GitHub Issues](https://github.com/asingingbird/buddy/issues) '
        '(see [Support](../support.md)); builds that set a support email also '
        'show **Contact support**.',
      ),
    );
    final zh = _read('website/content/zh/settings/index.md');
    for (final stale in ['未配置时隐藏', '仅在构建配置了', '官方版本']) {
      expect(zh, isNot(contains(stale)));
    }
    expect(
      zh,
      contains(
        '**隐私政策**打开隐私政策。反馈问题或提问请使用 '
        '[GitHub Issues](https://github.com/asingingbird/buddy/issues)'
        '（见[支持](../support.md)）；设置了支持邮箱的构建还会显示**联系支持**。',
      ),
    );
  });
}
