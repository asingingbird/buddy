import 'dart:convert';
import 'dart:io';

import 'package:buddy/core/byte_size.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/chat/tool_output_language.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/mcp/buddy_agents_server.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/services/network/proxy_settings_store.dart';
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/private_notes.dart';

// The twenty-second review's docs lines (2026-11-27): the design notes, the
// guides, the privacy pages, the translator notes and the code comments say
// what the app does now, and who decided it.

String _read(String path) => File(path).readAsStringSync();

/// [path]'s text with line breaks folded, so a sentence is found however the
/// file wraps it.
String _prose(String path) => _read(path).replaceAll(RegExp(r'\s+'), ' ');

/// [path]'s Dart comments as one line of prose.
String _comments(String path) => _read(
  path,
).replaceAll(RegExp(r'\s*///?\s*'), ' ').replaceAll(RegExp(r'\s+'), ' ');

/// The blank-line-separated paragraph of [path] that holds [phrase], folded.
String _paragraph(String path, String phrase) => _read(path)
    .split(RegExp(r'\n\s*\n'))
    .singleWhere(
      (p) => p.replaceAll(RegExp(r'\s+'), ' ').contains(phrase),
      orElse: () => '',
    )
    .replaceAll(RegExp(r'\s+'), ' ');

/// [text] from [start] up to (not including) [end].
String _between(String text, String start, String end) {
  final from = text.indexOf(start);
  expect(from, greaterThanOrEqualTo(0), reason: 'no "$start"');
  final to = text.indexOf(end, from + start.length);
  expect(to, greaterThan(from), reason: 'no "$end" after "$start"');
  return text.substring(from, to);
}

/// The table row of [path] that starts with [start].
String _row(String path, String start) => File(
  path,
).readAsLinesSync().singleWhere((l) => l.startsWith(start), orElse: () => '');

/// The `##` or `###` heading nearest above [phrase] in [text].
String _headingAbove(String text, String phrase) {
  final at = text.indexOf(phrase);
  expect(at, greaterThanOrEqualTo(0), reason: 'no "$phrase"');
  return RegExp(
    r'^#{2,3} .*$',
    multiLine: true,
  ).allMatches(text.substring(0, at)).last.group(0)!;
}

Map<String, dynamic> _arb(String lang) =>
    jsonDecode(_read('lib/l10n/app_$lang.arb')) as Map<String, dynamic>;

void main() {
  final en = _arb('en');

  group('DOC-Z08 the agent design and the MCP plan say what reaches the '
      'model', () {
    final design = _prose('docs/AGENT_DESIGN.md');

    test('(1) the Workshop server names its old name', () {
      expect(BuddyAgentsServer.serverName, 'workshop');
      expect(
        design,
        contains('named `workshop` (`buddy.agents` until 2026-11-26)'),
      );
    });

    test('(2) the helper writes the formats without the app\'s name', () {
      expect(AgentSchema.modelAgentFormat, 'agent/2');
      expect(AgentSchema.modelSkillFormat, 'skill/2');
      for (final stale in [
        'The helper produces a `buddy.agent/2`',
        '`buddy.agent/2` format) ship',
        'a good `buddy.skill/2` skill',
        '| `document_check` | a `buddy.agent/2`',
      ]) {
        expect(design, isNot(contains(stale)), reason: stale);
      }
      expect(
        design,
        contains('The helper produces an `agent/2` or `skill/2` document'),
      );
      expect(
        design,
        contains('| `document_check` | an `agent/2` or `skill/2` document |'),
      );
    });

    test('(3) MCP\'s input_required reaches the model as "the app"', () {
      final plan = _prose('docs/MCP_PLAN.md');
      const sent = McpInputRequiredException();
      expect(plan, contains('returns to the model as "${sent.message}"'));
      expect(
        plan,
        isNot(contains('returns to the model as "This tool needs input Buddy')),
      );
    });

    test('(4) §13 states the supersede rule as built', () {
      final testing = design.substring(design.indexOf('## 13. Testing'));
      expect(testing, isNot(contains('replaces the previous one in the pane')));
      expect(
        testing,
        contains('supersedes only the open ones for its own item'),
      );
    });
  });

  group('DOC-Z09 DESIGN.md and the Network guides as built', () {
    test('(1) the inventory names the neutral plate', () {
      expect(_prose('DESIGN.md'), contains('`neutralPlate`'));
    });

    test('(2) About has up to three StackedRows cards', () {
      final design = _prose('DESIGN.md');
      expect(design, isNot(contains("About's two cards")));
      expect(design, contains("About's cards (up to three)"));
    });

    test('(3) the proxy turns on only with every field valid', () {
      expect(_prose('DESIGN.md'), contains('until every field is valid'));
      expect(
        _prose('website/content/en/settings/index.md'),
        contains('and every field is valid'),
      );
      expect(
        _read('website/content/zh/settings/index.md'),
        contains('各项内容均有效'),
      );
    });
  });

  group('DOC-Z10 DESIGN.md\'s later sections and the Backup guides', () {
    test('(1) no currency work starts by itself', () {
      for (final dir in ['lib/features/convert', 'lib/services/convert']) {
        for (final f in Directory(dir).listSync().whereType<File>()) {
          expect(
            f.readAsStringSync(),
            isNot(contains('automatic: true')),
            reason: f.path,
          );
        }
      }
      expect(_prose('DESIGN.md'), isNot(contains('currency auto-refresh')));
      expect(
        _prose('website/content/en/settings/backup.md'),
        isNot(contains('currency-rate refresh')),
      );
      expect(
        _read('website/content/zh/settings/backup.md'),
        isNot(contains('汇率自动刷新')),
      );
      expect(
        _comments('lib/core/activity_registry.dart'),
        isNot(contains('a currency refresh')),
      );
    });

    test('(2) the tool output\'s code detection as built', () {
      expect(toolOutputCodeLanguage('<html><body>Hi</body></html>'), 'html');
      final rule = _paragraph('DESIGN.md', 'toolOutputCodeLanguage');
      expect(rule, contains('`<html`'));
      expect(rule, contains('70%'));
      expect(rule, isNot(contains('their own structure on every line')));
    });

    test('(3) Backup writes B and TB too', () {
      expect(formatByteSize(512, style: ByteSizeStyle.backup), '512 B');
      expect(formatByteSize(2 << 40, style: ByteSizeStyle.backup), '2.0 TB');
      final sizes = _paragraph('DESIGN.md', 'formatByteSize');
      expect(sizes, contains('B under 1 KB'));
      expect(sizes, contains('TB from 1024 GB'));
    });

    test('(4) the settings no backup carries', () {
      for (final key in [
        'files.lastSaveFolder',
        'files.lastOpenFolder',
        AttachmentStore.incognitoKey,
        ...SettingsRepo.retiredKeys,
      ]) {
        expect(SettingsRepo.isBackedUp(key), isFalse, reason: key);
      }
      final list = _paragraph('DESIGN.md', '`SettingsRepo.isBackedUp`');
      for (final named in [
        'files.lastSaveFolder',
        'files.lastOpenFolder',
        'retired keys',
        'Incognito list',
      ]) {
        expect(list, contains(named), reason: named);
      }
    });
  });

  test('DOC-Z11 the backup design carries the proxy', () {
    final design = _prose('docs/BACKUP_SECRETS_DESIGN.md');
    expect(
      design,
      contains('| Proxy password | `${ProxySettingsStore.passwordRef}` |'),
    );
    expect(
      _row('docs/BACKUP_SECRETS_DESIGN.md', '| Settings |'),
      contains('Settings › Network'),
    );
    expect(
      _paragraph('docs/BACKUP_SECRETS_DESIGN.md', '**Keys only when asked.**'),
      contains("the proxy's password"),
    );
    expect(design, contains('**${en['backupDestinationProxyName']}**'));
  });

  group('DOC-Z12 older drift in the maintained design docs', () {
    test('(1) the backup design quotes the backup\'s own texts', () {
      final design = _prose('docs/BACKUP_SECRETS_DESIGN.md');
      expect(design, contains('**${en['backupNeedsOkTitle']}**'));
      expect(design, contains('“${en['backupSaving']}”'));
      expect(design, isNot(contains('Saving the file…')));
    });

    test('(2) unsure lines are units\' placeholders, and the OCR tool\'s '
        'paragraph path is history', () {
      final design = _prose('docs/IMAGE_TRANSLATION_DESIGN.md');
      final rendering = _between(design, '### 5.9 Rendering', '### 5.10');
      expect(
        rendering,
        isNot(contains('out of structuring, translation and drawing')),
      );
      expect(rendering, contains('`[id, null]`'));
      expect(design, isNot(contains("The OCR tool's paragraph path finds")));
    });

    test(
      '(3) the real-name check leaves out its own file',
      skip: skipWithoutPrivateNote('docs/OWNER_PRIVACY_TODO.md'),
      () {
        final todo = _read('docs/OWNER_PRIVACY_TODO.md');
        final check = _between(
          todo,
          'The real name may appear only in',
          '\n```\n',
        );
        expect(check, contains("':!docs/OWNER_PRIVACY_TODO.md'"));
      },
    );
  });

  group('DOC-Z13 the upload guides and the Web access guide', () {
    // The owner's answer of 2026-11-27 sends every file as the user chose
    // it, one Buddy can't read too, so no guide says one isn't sent.
    test('(1) no guide says a file Buddy can\'t read isn\'t sent', () {
      for (final (tool, zh) in [
        ('chat', '不会从中移除任何信息'),
        ('draw', 'Buddy 不会移除任何内容'),
        ('ocr', 'Buddy 不会移除任何内容'),
      ]) {
        expect(
          _prose('website/content/en/tools/$tool.md'),
          allOf(
            isNot(contains("can't read well enough to remove them")),
            contains('removes nothing'),
          ),
          reason: tool,
        );
        expect(
          _read('website/content/zh/tools/$tool.md'),
          allOf(isNot(contains('因而无法移除这些信息')), contains(zh)),
          reason: tool,
        );
      }
    });

    test('(2) the English guide gives the credentials\' remedy', () {
      expect(
        en['endpointCredentialsRefused'],
        contains('enter the API key in its own field'),
      );
      expect(
        _prose('website/content/en/settings/web-search.md'),
        contains('enter the key in the API key field'),
      );
    });
  });

  test(
    'DOC-Z14 with the proxy off, reading pages always connects directly',
    () {
      expect(
        _prose('website/content/en/settings/index.md'),
        contains(
          'except when it reads pages and pictures, which always connect '
          'directly',
        ),
      );
      expect(
        _read('website/content/zh/settings/index.md'),
        contains('但读取网页和图片时始终直接连接'),
      );
      expect(
        _prose('DESIGN.md'),
        contains('except the page reader (`WebFetcher`'),
      );
      expect(
        _comments('lib/services/network/network_proxy.dart'),
        contains('`WebFetcher` always connects directly'),
      );
    },
  );

  group('DOC-Z15 and SET-51 line 13: what requests say about the app', () {
    test('(1) only the clients that set an agent send neutralUserAgent', () {
      // A tool client sets none, so dart:io's own goes.
      expect(
        toolBaseOptions().headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('user-agent')),
      );
      final design = _between(
        _prose('DESIGN.md'),
        '### What requests say about the app',
        '## 6. Interaction',
      );
      expect(design, isNot(contains('every client sends one User-Agent')));
      expect(design, contains('Dart/<version> (dart:io)'));
      expect(
        _comments('lib/services/weather/photon_geocoder.dart'),
        isNot(contains('every other client sends `neutralUserAgent`')),
      );
      expect(
        _comments('lib/core/user_agent.dart'),
        contains('the update check'),
      );
    });

    test('(2) the update check carries no version', () {
      expect(
        _comments('lib/services/update/update_checker.dart'),
        isNot(contains('Each request carries the running version')),
      );
      // The two test titles, one of them split across two strings.
      final titles = _prose('test/update_check_test.dart');
      expect(titles, isNot(contains("neutral agent and the ' 'version")));
      expect(titles, isNot(contains('neutral agent and the version')));
      expect(
        _comments('test/release_dist_channel_test.dart'),
        isNot(contains('reads as flathub at run time')),
      );
    });

    test('(3) the privacy rows say its address names the app', () {
      for (final path in ['PRIVACY.md', 'website/content/en/privacy.md']) {
        final row = _prose(path);
        expect(row, contains('at an address that names the app'), reason: path);
        expect(row, contains('the version you run in its headers'));
      }
      final zh = _read('website/content/zh/privacy.md');
      expect(zh, contains('其地址含有应用名称'));
      expect(zh, contains('请求头中既不含应用名称'));
    });
  });

  test('DOC-Z16 the privacy pages name the Sentence of the day request', () {
    expect(
      _row('website/content/en/privacy.md', '| Look up a word |'),
      contains('Sentence of the day'),
    );
    expect(_row('website/content/zh/privacy.md', '| 查询单词 |'), contains('每日一句'));
  });

  group('DOC-Z17 the design docs credit each choice to who made it', () {
    test('(1) SET-49 line 11: the note verbatim, the whole-heading fit the '
        'owner\'s', () {
      const note =
          'with the owner\'s note: "but should align the "auto detect" '
          'button and the word "Capabilities""';
      // How the button lines up is the owner's since SET-51.15 B. The fit
      // tested on the whole heading, the builder's reading of B until then,
      // is the owner's since they kept it (2026-11-29, CAP-HEADING-FIT A).
      const fit = 'The fit is tested on the whole heading on one line';
      const answer = '(owner, 2026-11-29, CAP-HEADING-FIT A';
      final design = _paragraph('DESIGN.md', 'SET-49 line 11 B');
      expect(design, contains(note));
      expect(design, contains(fit));
      expect(design, contains(answer));
      expect(design, isNot(contains("builder's reading")));
      expect(design, isNot(contains('not put to the owner')));
      expect(design, contains('SET-51.15 B'));
      final header = _comments(
        'lib/features/providers/capability_probe_header.dart',
      );
      expect(header, contains(note));
      expect(header, contains(fit));
      expect(header, contains(answer));
      expect(header, isNot(contains("builder's reading")));
      expect(header, isNot(contains('not put to the owner')));
      expect(header, contains('SET-51.15 B'));
    });

    test('(2) SPEECH-50.3: the call circle\'s Warming up', () {
      final design = _paragraph('DESIGN.md', 'in place of the equalizer');
      expect(design, contains('`5b804851`'));
      expect(design, contains('2026-11-26, open decisions, SPEECH-50.3 A'));
      expect(
        design,
        isNot(contains('event (owner, 2026-11-25, SPEECH-50 line 3 A)')),
      );
    });

    test('(3) CHAT-54.3: never folded is the coordinator\'s ruling', () {
      final design = _paragraph('DESIGN.md', 'never folded here');
      expect(design, isNot(contains('exactly as in a reply')));
      expect(design, contains("coordinator's ruling, 2026-11-20"));
    });

    test('(4) TR-44.3: the paragraph offset is the builder\'s', () {
      final design = _prose('docs/IMAGE_TRANSLATION_DESIGN.md');
      expect(
        design,
        isNot(
          contains(
            "keeps its lines on the source's (owner, 2026-11-25, TR-44.3 A)",
          ),
        ),
      );
      // Since the owner's REG-315.3 B (2026-11-28) all text is laid out at
      // 1.05 of its size a line and a plate holds the marks, so a filled
      // paragraph's box is no longer moved by the room marks take (8e0acea1's
      // offset, a builder's addition); bb4e805e centres it on the rows its
      // lines take again, for rounding, so it keeps its lines on the source's.
      final fill = _paragraph(
        'docs/IMAGE_TRANSLATION_DESIGN.md',
        'A paragraph that fills its block',
      );
      expect(fill, contains("keeps its lines on the source's"));
      expect(fill, isNot(contains('its box moved by the room this takes')));
      expect(design, contains('2026-11-28, REG-315.3 B'));
    });
  });

  group('DOC-Z18 builders\' defaults read as builders\'', () {
    // Since kept by the owner (2026-11-27, CH-2 A and CH-16 A; DOC-AA13),
    // so they read as the owner's, no longer unconfirmed.
    test('(1) the Workshop helper\'s fallbacks, now the owner\'s', () {
      final rule = _paragraph(
        'docs/AGENT_DESIGN.md',
        'In the language the user writes',
      );
      expect(rule, contains('(CH-2 A)'));
      expect(rule, contains('(CH-16 A)'));
      expect(rule, isNot(contains("builder's default")));
      expect(rule, isNot(contains('has not confirmed')));
    });

    test('(2) Weather\'s missing-unit line, since chosen by the owner', () {
      // The owner kept it as built and reworded its Chinese (2026-11-27,
      // TOOLS-50.2 A), so it reads as theirs, no longer a builder's.
      final rule = _paragraph('DESIGN.md', "Couldn't load the weather in °F");
      expect(rule, contains('TOOLS-50.2 A'));
      expect(rule, isNot(contains("builder's default")));
    });

    // Since answered by the owner (CH-10, 2026-11-27, note: "show a dialog
    // before downloading, let uer choose").
    test('(3) the APK to download, now the owner\'s', () {
      final apk = _paragraph(
        'DESIGN.md',
        "An `.apk` build's Download version X first asks",
      );
      expect(apk, contains('CH-10'));
      expect(apk, isNot(contains("builder's default")));
    });

    // The refusal of an unreadable picture or video went with the owner's
    // answer of 2026-11-27; which photos go as they are was the default
    // until the owner chose it (2026-11-27, PHOTO-ASIS-SIZE B, then
    // PHOTO-DETAILS-UNREAD B: back to 2048 px).
    test('(4) which Chat photos go as they are, now the owner\'s', () {
      final rule = _paragraph('DESIGN.md', 'PHOTO-DETAILS-UNREAD B');
      expect(rule, contains('at most 2048 px on its longer side'));
      expect(rule, isNot(contains('at most 8000 px on its longer side')));
      expect(rule, isNot(contains('Which photos go as they are')));
    });

    test('(5) the code comments', () {
      // Each choice the owner kept on 2026-11-27 (DOC-AA13).
      for (final (path, answers) in [
        (
          'lib/features/agents/workshop/workshop_helper.dart',
          ['CH-2 A', 'CH-16 A'],
        ),
        ('lib/features/agents/workshop/workshop_controller.dart', ['CH-16 A']),
        ('lib/features/convert/convert_controller.dart', ['CH-31 A']),
      ]) {
        final comments = _comments(path);
        for (final answer in answers) {
          expect(comments, contains('(2026-11-27, $answer)'), reason: path);
        }
        expect(comments, isNot(contains("builder's default")), reason: path);
        expect(comments, isNot(contains('has not confirmed')), reason: path);
      }
      // Which photos go as they are and the colour profile of a remade one
      // are the owner's since PHOTO-DETAILS-UNREAD B and COLOUR-PROFILE B
      // (2026-11-27).
      final policy = _comments('lib/features/chat/chat_attachment_policy.dart');
      expect(policy, contains('PHOTO-DETAILS-UNREAD B'));
      expect(policy, contains('COLOUR-PROFILE B'));
      expect(policy, isNot(contains("builder's default")));
      // Weather's missing-unit line is the owner's since TOOLS-50.2 A.
      final weather = _comments('lib/features/weather/weather_screen.dart');
      expect(weather, contains('TOOLS-50.2 A'));
      expect(weather, isNot(contains("builder's default")));
    });
  });

  test('DOC-Z22 the Weather and Convert comments describe their code', () {
    final weather = _read('lib/features/weather/weather_screen.dart');
    expect(weather, isNot(contains('/// A pill-shaped model picker button')));
    expect(
      weather,
      matches(RegExp(r'///[^\n]*\n(?:///[^\n]*\n)*class _CountryCard ')),
    );
    final convert = _comments('lib/features/convert/convert_controller.dart');
    expect(convert, isNot(contains('the cache is cleared hourly')));
    expect(convert, isNot(contains('previous hour → clear it')));
    expect(
      _comments('lib/features/convert/currency_info.dart'),
      isNot(contains('in fx_client.dart')),
    );
  });

  test('DOC-Z29 the zh backup guide names the proxy and its password', () {
    const path = 'website/content/zh/settings/backup.md';
    expect(_row(path, '| **应用设置** |'), contains('代理'));
    expect(_row(path, '| **API 密钥** |'), contains('代理密码'));
  });

  test('DOC-Z30 the uploads paragraph is not under the proxy heading', () {
    for (final (path, phrase) in [
      ('website/content/en/privacy.md', 'Buddy sends each file you attach'),
      ('website/content/zh/privacy.md', 'Buddy 会把你添加的每个文件'),
    ]) {
      expect(
        _headingAbove(_read(path), phrase),
        isNot(contains('{ #proxy }')),
        reason: path,
      );
    }
  });

  test('DOC-Z31 reading pages names the proxy with the IP address', () {
    final en = _between(
      _prose('website/content/en/settings/web-search.md'),
      '## Reading pages',
      'Buddy opens a page without asking',
    );
    expect(en, contains('IP address'));
    expect(en, contains('Settings → Network'));
    expect(en, isNot(contains('No reader or proxy service')));
    final zh = _between(
      _read('website/content/zh/settings/web-search.md'),
      '## 读取网页',
      '模型读取的每个网页',
    );
    expect(zh, contains('IP 地址'));
    expect(zh, contains('设置 → 网络'));
    expect(zh, isNot(contains('网页阅读服务或代理服务')));
  });

  test('DOC-Z32 no zh guide calls the Tools tab 工具', () {
    for (final f
        in Directory('website/content/zh')
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.md'))) {
      final text = f.readAsStringSync();
      expect(text, isNot(contains('从工具打开')), reason: f.path);
      expect(text, isNot(contains('工具中打开')), reason: f.path);
    }
  });

  test('DOC-Z33 translator notes say what each text is', () {
    final restated = RegExp(r'^Backup flow: [a-z ]+\.$');
    for (final MapEntry(:key, :value) in en.entries) {
      if (!key.startsWith('@') || key.startsWith('@@') || value is! Map) {
        continue;
      }
      final note = value['description'];
      // Orphan notes with no message are set aside (other.md, wording).
      if (note is! String || en[key.substring(1)] is! String) continue;
      expect(note, isNot(startsWith('Description for ')), reason: key);
      expect(note, isNot(matches(restated)), reason: key);
      expect(note.toLowerCase(), isNot(contains('snackbar')), reason: key);
    }
    String note(String key) => (en['@$key'] as Map)['description'] as String;
    expect(note('historyItemDeleted'), contains('MCP server'));
    expect(note('settingsAbout'), contains('Check for updates'));
  });

  test('DOC-Z35 on-device models run on the device, not only a computer', () {
    for (final (path, stale) in [
      ('website/content/en/index.md', 'live entirely on your computer'),
      ('website/content/en/on-device.md', 'computer'),
      ('website/content/en/privacy.md', 'run entirely on your computer'),
      ('website/content/en/tools/ocr.md', 'Reads the text on your computer'),
      ('website/content/zh/index.md', '完全在你电脑上运行'),
      ('website/content/zh/on-device.md', '在你自己的电脑上运行'),
      ('website/content/zh/on-device.md', '使用电脑的内存'),
      ('website/content/zh/privacy.md', '完全在你的电脑上运行'),
      ('website/content/zh/tools/ocr.md', '在你的电脑上读取文字'),
    ]) {
      expect(_prose(path), isNot(contains(stale)), reason: '$path: $stale');
    }
    expect(
      _prose('website/content/en/on-device.md'),
      contains('run on your own device'),
    );
  });

  test('DOC-Z36 the privacy texts name Forms & synonyms as the app does', () {
    final name = en['dictionaryFormsSynonyms'] as String;
    expect(name, 'Forms & synonyms');
    for (final path in ['PRIVACY.md', 'website/content/en/privacy.md']) {
      final text = _read(path);
      expect(text, contains(name), reason: path);
      expect(text, isNot(contains('Forms & Synonyms')), reason: path);
    }
  });

  test('SET-52 line 9 no comment names the removed on-device chat models', () {
    for (final f in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final text = f.readAsStringSync();
      for (final stale in ['GGUF', 'OnDeviceModelManager', 'qwen3.5-4b']) {
        expect(text, isNot(contains(stale)), reason: '${f.path}: $stale');
      }
    }
  });
}
