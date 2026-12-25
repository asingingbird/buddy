import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The owner's answers to the nineteenth review's privacy cards (owner,
// 2026-11-18): the policy and the website's privacy pages, in English and
// Chinese, say the same thing in the owner's words.

const _policy = 'PRIVACY.md';
const _en = 'website/content/en/privacy.md';
const _zh = 'website/content/zh/privacy.md';

/// [path]'s text with line breaks folded, so a sentence is found however the
/// file wraps it.
String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

/// The lines of [path] that equal [line].
Iterable<String> _exactly(String path, String line) =>
    File(path).readAsLinesSync().where((l) => l == line);

void main() {
  test('DOC-W08 A the policy lists the Scribe link fetch after web search', () {
    const row =
        "| Summarize a link in Scribe | A request for the page at the link you entered, whatever page reading is set to | The page's website, directly from your device; it sees your IP address |";
    final lines = File(_policy).readAsLinesSync();
    final at = lines.indexOf(row);
    expect(at, greaterThan(0));
    expect(lines[at - 1], startsWith('| Web search and page reading |'));
    expect(_exactly(_policy, row), hasLength(1));
    // "Last updated" moved with the answer: the day it was built, or later.
    final updated = RegExp(
      r'^\*\*Last updated:\*\* (\d{4}-\d{2}-\d{2})$',
      multiLine: true,
    ).firstMatch(File(_policy).readAsStringSync());
    expect(
      DateTime.parse(updated![1]!).isBefore(DateTime(2026, 11, 18)),
      isFalse,
    );
  });

  test('DOC-W08 A the website rows name the Workshop and Lookup searches', () {
    // The other columns of the two web rows stay as they were.
    const rows = {
      _en: [
        "| Use web search in Chat, the Workshop or Call's Free talk, or get an AI answer for a rare word in Lookup (its model may search) | Configured search engines and built-in keyless services. Without a saved order, engines with usable keys are tried first. A saved order stays as you arranged it when keys change; keyless Exa and Parallel can still receive queries on fallback | The search query |",
        "| Let the model read web pages in Chat, the Workshop or Call's Free talk | The websites the model chooses to read, directly from your device; they see your IP address, as when you open a link | A request for each page |",
        "| Look up a word | Youdao and Free Dictionary API; your configured Lookup model; when the model searches for a rare word's AI answer, the search engines in the web search row | The word; every new word also goes to the model for Forms & synonyms, not only rare words; the model's search queries; with Sentence of the day on, the first time you open Lookup each day, a request to the model for a quotation, with no word of yours in it |",
      ],
      _zh: [
        '| 在聊天、工坊或通话的自由对话中使用联网搜索，或在词典中为罕见词获取 AI 回答（模型可能会搜索） | 已配置引擎及内置免密钥服务。没有已保存的顺序时，先尝试有可用密钥的引擎。修改密钥不会改变你已保存的顺序；回退时仍可能将查询发送给免密钥的 Exa 和 Parallel | 搜索内容 |',
        '| 在聊天、工坊或通话的自由对话中让模型读取网页 | 模型选择读取的网站，由你的设备直接访问；这些网站会看到你的 IP 地址，就像你打开链接时一样 | 对每个网页的请求 |',
        '| 查询单词 | 有道词典、Free Dictionary API 及你配置的词典模型；模型为罕见词的 AI 回答联网搜索时，还有联网搜索一行中的搜索引擎 | 单词；每个新单词也会发送给模型生成形态与近义词，而不只是罕见词；模型的搜索内容；开启每日一句时，每天首次打开词典会向模型请求一句引文，其中不含你的任何单词 |',
      ],
    };
    const before = {
      _en: [
        '| Use web search in Chat |',
        '| Let the model read web pages in Chat |',
        '| Look up a word | Youdao and Free Dictionary API; your configured Lookup model |',
      ],
      _zh: [
        '| 在聊天中使用联网搜索 |',
        '| 在聊天中让模型读取网页 |',
        '| 查询单词 | 有道词典、Free Dictionary API 及你配置的词典模型 |',
      ],
    };
    for (final path in [_en, _zh]) {
      for (final row in rows[path]!) {
        expect(_exactly(path, row), hasLength(1), reason: '$path: $row');
      }
      final lines = File(path).readAsLinesSync();
      for (final start in before[path]!) {
        expect(
          lines.where((l) => l.startsWith(start)),
          isEmpty,
          reason: '$path: $start',
        );
      }
    }
  });

  test("DOC-W14 A the Chinese page names Call's 美音 and 英音 buttons", () {
    // The buttons as the Chinese app shows them.
    final zh =
        jsonDecode(File('lib/l10n/app_zh.arb').readAsStringSync())
            as Map<String, dynamic>;
    expect([zh['callPronHearUs'], zh['callPronHearUk']], ['美音', '英音']);
    expect(
      _exactly(_zh, '| 在通话中播放单词的美音/英音录音 | 有道词典 | 你在发音反馈中点击美音或英音的单词 |'),
      hasLength(1),
    );
    final text = File(_zh).readAsStringSync();
    expect(text, isNot(contains('US/UK')));
    expect(text, isNot(contains('US 或 UK')));
    // The English pages keep the English app's US and UK.
    for (final path in [_policy, _en]) {
      expect(
        _prose(path),
        contains('Play a US/UK word recording in Call'),
        reason: path,
      );
    }
  });

  test('DOC-W17 the pages say a file goes as the user chose it (owner, '
      '2026-11-27)', () {
    // The owner dropped the promise to remove hidden details (owner,
    // 2026-11-19), brought it back for every photo, video and PDF (owner,
    // 2026-11-26, DATA-59 "Photo and video details" A), then dropped it
    // again (owner, 2026-11-27): the fitting and the phone's 4096 px picks
    // stay.
    const now = {
      _policy:
          'Buddy sends each file you attach to the provider exactly as you chose it, and removes nothing from it: the details a photo, video or document carries go with it, such as where and when a photo was taken or a video recorded, with which phone or camera, and who wrote a document and with which app. Buddy does not remove sensitive details from what you attach; that is left to you, so check what you attach before you send it.',
      _en:
          "Buddy sends each file you attach to your chosen provider exactly as you chose it, and removes nothing from it: the details a photo, video or document carries go with it, such as where and when a photo was taken or a video recorded, with which phone or camera, and who wrote a document and with which app. Buddy doesn't remove sensitive details from what you attach; that's up to you, so check what you attach before you send it.",
      _zh:
          'Buddy 会把你添加的每个文件按你选择时的原样发送给所选服务商，不会从中移除任何内容：照片、视频或文档带有的信息会一并发送，例如照片的拍摄地点和时间、视频的录制地点和时间、所用的手机或相机，以及文档的作者和制作它的应用。Buddy 不会替你移除所添加文件中的敏感信息，这由你自己决定，因此请在发送前检查你添加的内容。',
    };
    const before = {
      _policy: [
        'Before OCR sends a picture to a configured vision-model provider',
        'Ordinary pictures keep every pixel',
        // The clause of 2026-11-18, untrue for a phone's picks.
        'in OCR, only pictures over the documented vision size limits are fitted',
        // The promise the owner dropped on 2026-11-19.
        'Buddy removes hidden location, time and camera details',
        'Removing these details keeps every pixel',
        // What the pages said from 2026-11-19 to 2026-11-26.
        'Buddy sends a photo or video to a provider as you attached it',
        'a fitted picture can keep these details',
        // What the pages said from 2026-11-26 to 2026-11-27 (DATA-59).
        'Before Buddy sends a photo, video or PDF to a provider, it removes',
        'Buddy does not send a picture or video it cannot read',
      ],
      _en: [
        'OCR removes hidden photo location',
        'Ordinary images keep all pixels',
        'in OCR, images over the vision limits are fitted',
        'remove hidden photo location, time and camera',
        'Removing them keeps all pixels',
        'Buddy sends a photo or video to your chosen provider as you attached',
        'a fitted image can keep these details',
        'Before Buddy sends a photo, video or PDF to your chosen provider',
        "Buddy doesn't send a picture or video it can't read",
      ],
      _zh: [
        'OCR 把图片发给所选视觉模型服务商前',
        '普通图片保留全部像素',
        'OCR 中只有超过视觉输入限制的图片才会按限制缩放或重新编码',
        '会移除隐藏的位置、时间和相机信息',
        '移除这些信息不会改变像素和方向',
        'Buddy 会把你添加的照片或视频原样发送给所选服务商',
        '缩放后的图片仍可能保留这些信息',
        'Buddy 在把照片、视频或 PDF 发送给所选服务商之前，会移除',
        'Buddy 无法读取以移除这些信息的图片或视频不会被发送',
      ],
    };
    for (final path in now.keys) {
      final text = _prose(path);
      expect(text, contains(now[path]), reason: path);
      for (final sentence in before[path]!) {
        expect(text, isNot(contains(sentence)), reason: path);
      }
    }
  });

  test('DOC-R30 A the Workshop clause names the MCP servers and hosts', () {
    // Each row keeps its feature and the attached-session clause after it.
    const rows = {
      _policy: (
        '| Chat, agents, drawing, translation, summarizing and other AI features |',
        'In the agent Workshop, also the agents and skills from your library that the helper reads, the names and host names of the MCP servers you added when the helper lists them (never their keys; a host name that looks like it holds a secret is shortened to its main domain), and any chat or Draw session you attach (the turns you keep checked;',
      ),
      _en: (
        '| Use an agent, skills or the Workshop |',
        'the Workshop helper can read the full text of the Chat and Draw agents and the skills in your library, the names and host names of the MCP servers you added (never their keys; a host name that looks like it holds a secret is shortened to its main domain), and any chat or Draw session you attach (the turns you keep checked;',
      ),
      _zh: (
        '| 使用智能体、技能或工坊 |',
        '工坊助手可读取库中聊天和画图智能体以及技能的全文、你添加的 MCP 服务器的名称和主机名（不含密钥；看起来含有密钥的主机名只保留主域名），以及你附加的对话或画图（你保留勾选的轮次；',
      ),
    };
    const before = {
      _policy: 'that the helper reads, and any chat or Draw session you attach',
      _en: 'skills in your library and any chat or Draw session you attach',
      _zh: '工坊助手可读取库中聊天智能体与技能的全文，以及你附加的对话或画图',
    };
    for (final MapEntry(key: path, value: (feature, clause)) in rows.entries) {
      final lines = File(path).readAsLinesSync();
      expect(
        lines.where((l) => l.startsWith(feature) && l.contains(clause)),
        hasLength(1),
        reason: path,
      );
      expect(_prose(path), isNot(contains(before[path]!)), reason: path);
    }
  });

  // DOC-X02 (owner, 2026-11-24, A): the policy and the website's privacy
  // pages name the two built-in MCP servers beside the ones you add, and §4
  // says they stay listed and how their keys go, as Settings now allows
  // (REG-308 A).
  test('DOC-X02 A the built-in MCP servers are named, and their keys go in '
      'Settings', () {
    for (final (path, names) in [
      (_policy, ['Context7 (run by Upstash)', 'GitHub', 'servers you add']),
      (_en, ['Context7 (run by Upstash)', 'GitHub', 'one you added']),
      (_zh, ['Context7（由 Upstash 运营）', 'GitHub', '你添加的服务器']),
    ]) {
      final row = File(path)
          .readAsLinesSync()
          .where((l) => l.startsWith('| ') && l.contains('MCP'))
          .where((l) => l.contains('Context7'));
      expect(row, hasLength(1), reason: path);
      for (final name in names) {
        expect(row.single, contains(name), reason: '$path: $name');
      }
    }
    for (final (path, gone) in [
      (_policy, '| MCP servers you add |'),
      (_en, '| Use an MCP server you added |'),
      (_zh, '| 使用你添加的 MCP 服务器 |'),
    ]) {
      expect(File(path).readAsStringSync(), isNot(contains(gone)));
    }
    final policy = _prose(_policy);
    expect(
      policy,
      isNot(contains('or an MCP server and its token, at any time')),
    );
    expect(
      policy,
      contains(
        'an MCP server you added and its token, at any time. The built-in '
        'MCP servers, Context7 and GitHub, stay listed; their keys can be '
        'removed in Settings › MCP servers.',
      ),
    );
  });

  // DOC-X09 (owner, 2026-11-24, B): the policy, which the website shows
  // whole, names no build a user never gets, and the Linux install page's
  // section on running a development checkout moves to the README's
  // developer notes (the website covers only the installed app).
  test('DOC-X09 B no debug or development build on the policy or the '
      'website; the launcher note in the README', () {
    final policy = _prose(_policy);
    for (final gone in [
      'debug builds may write',
      'Development builds may write local debug logs',
      'release builds have no diagnostics timeline',
    ]) {
      expect(policy, isNot(contains(gone)), reason: gone);
    }
    expect(policy, contains('Linux credentials use `secure_store.enc`.'));
    expect(
      policy,
      contains(
        '## 7. Diagnostics Buddy has no in-app diagnostics recorder or '
        'automatic crash reporting. ## 8.',
      ),
    );
    final pattern = RegExp(
      r'development checkout|dev build|debug build|运行开发版本|开发版本|调试版本',
      caseSensitive: false,
    );
    for (final file in [
      for (final lang in ['en', 'zh'])
        ...Directory(
          'website/content/$lang',
        ).listSync(recursive: true).whereType<File>(),
    ]) {
      expect(
        pattern.allMatches(file.readAsStringSync()).map((m) => m[0]),
        isEmpty,
        reason: file.path,
      );
    }
    final readme = _prose('README.md');
    expect(readme, contains('`make linux` runs `make linux-desktop-entry`'));
    expect(readme, contains('desktop-file-utils'));
  });
}
